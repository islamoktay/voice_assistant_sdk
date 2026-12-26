package com.voiceassistant.flutter

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AutomaticGainControl
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.view.KeyEvent
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Flutter plugin bridging Android native audio capture, BT/BLE/wired routing,
 * OS audio-focus interruptions, hardware PTT key events, microphone permission
 * requests, zero-OOM streaming asset extraction, and Android Keystore-wrapped
 * telemetry key management.
 */
class VoiceAssistantFlutterPlugin :
  FlutterPlugin,
  MethodChannel.MethodCallHandler,
  ActivityAware,
  PluginRegistry.RequestPermissionsResultListener {
  companion object {
    const val METHOD_CHANNEL = "voice_assistant_flutter/platform"
    const val ROUTES_CHANNEL = "voice_assistant_flutter/audio_routes"
    const val INTERRUPTIONS_CHANNEL = "voice_assistant_flutter/audio_interruptions"
    const val FRAMES_CHANNEL = "voice_assistant_flutter/audio_frames"
    const val HARDWARE_PTT_CHANNEL = "voice_assistant_flutter/hardware_ptt"

    /** Common Samsung Galaxy Tab Active5 Active Key scan/key code. */
    const val SAMSUNG_ACTIVE_KEY_CODE = 1015

    private const val PERMISSION_REQUEST_CODE = 41821
    private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
    private const val PREFS_NAME = "voice_assistant_telemetry_keystore"
    private const val DEFAULT_KEY_ALIAS = "voice_assistant_telemetry_key_v1"

    private val mainHandler = Handler(Looper.getMainLooper())
    private val keystoreLock = Any()

    @Volatile
    private var hardwarePttSink: EventChannel.EventSink? = null

    /**
     * Optional key-code allowlist matching hardware PTT keys (e.g., Samsung
     * Galaxy Tab Active5 Active Key, headset hook, or custom enterprise keys).
     */
    @Volatile
    var pttKeyCodes: Set<Int> = setOf(
      KeyEvent.KEYCODE_HEADSETHOOK,
      KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
      KeyEvent.KEYCODE_STEM_PRIMARY,
      SAMSUNG_ACTIVE_KEY_CODE,
    )

    /**
     * Call from the host Activity's `dispatchKeyEvent(event)` to forward
     * hardware Active Key or Bluetooth headset PTT events to Dart.
     *
     * Returns `true` when the key event matched [pttKeyCodes] and was emitted.
     */
    @JvmStatic
    fun dispatchKeyEvent(event: KeyEvent): Boolean {
      if (!pttKeyCodes.contains(event.keyCode)) {
        return false
      }
      val type = when (event.action) {
        KeyEvent.ACTION_DOWN -> "press"
        KeyEvent.ACTION_UP -> if (event.isCanceled) "cancel" else "release"
        else -> return false
      }
      val source = when (event.keyCode) {
        KeyEvent.KEYCODE_HEADSETHOOK,
        KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> "bluetooth_headset"
        KeyEvent.KEYCODE_STEM_PRIMARY,
        SAMSUNG_ACTIVE_KEY_CODE -> "active_key"
        else -> "custom"
      }
      val payload = mapOf(
        "source" to source,
        "type" to type,
        "isRepeat" to (event.repeatCount > 0),
        "repeatCount" to event.repeatCount,
        "keyCode" to event.keyCode,
        "timestampMs" to System.currentTimeMillis(),
      )
      if (hardwarePttSink == null) {
        return false
      }
      mainHandler.post { hardwarePttSink?.success(payload) }
      return true
    }
  }

  private lateinit var appContext: Context
  private lateinit var flutterAssets: FlutterPlugin.FlutterAssets
  private lateinit var audioManager: AudioManager
  private lateinit var methodChannel: MethodChannel
  private lateinit var routeChannel: EventChannel
  private lateinit var interruptionChannel: EventChannel
  private lateinit var frameChannel: EventChannel
  private lateinit var hardwarePttChannel: EventChannel

  private var activityBinding: ActivityPluginBinding? = null
  private var currentActivity: Activity? = null
  private var pendingPermissionResult: MethodChannel.Result? = null

  @Volatile
  private var routeSink: EventChannel.EventSink? = null
  @Volatile
  private var interruptionSink: EventChannel.EventSink? = null
  @Volatile
  private var frameSink: EventChannel.EventSink? = null
  private var myHardwarePttSink: EventChannel.EventSink? = null

  // Single serial executor for all AudioRecord lifecycle operations, routing
  // changes, asset extraction, and Keystore calls so start/stop/abort/stream
  // never race across threads and the Android UI thread is never blocked.
  private val ioExecutor = Executors.newSingleThreadExecutor()
  private val isRecording = AtomicBoolean(false)
  private val isStreaming = AtomicBoolean(false)
  private var recordingThread: Thread? = null
  private var streamingThread: Thread? = null
  private var activeRecorder: AudioRecord? = null
  private var activeStreamRecorder: AudioRecord? = null
  private var activeAgc: AutomaticGainControl? = null
  private var recordedPcmBytes: ByteArrayOutputStream? = null
  private var audioFocusRequest: AudioFocusRequest? = null
  private var previousAudioMode: Int? = null
  @Volatile
  private var selectedRoute: String = "builtInMic"

  private val focusListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
    when (focusChange) {
      AudioManager.AUDIOFOCUS_LOSS -> emitInterruption("audioFocusLoss", "Audio focus lost.")
      AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
      AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK ->
        emitInterruption("audioFocusLossTransient", "Transient audio focus loss.")
    }
  }

  private val deviceCallback = object : AudioDeviceCallback() {
    override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
      emitAvailableRoutes()
    }

    override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
      emitAvailableRoutes()
    }
  }

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    appContext = binding.applicationContext
    flutterAssets = binding.flutterAssets
    audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
    methodChannel.setMethodCallHandler(this)

    routeChannel = EventChannel(binding.binaryMessenger, ROUTES_CHANNEL)
    routeChannel.setStreamHandler(object : EventChannel.StreamHandler {
      override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        routeSink = events
        audioManager.registerAudioDeviceCallback(deviceCallback, mainHandler)
        emitAvailableRoutes()
      }

      override fun onCancel(arguments: Any?) {
        routeSink = null
        try {
          audioManager.unregisterAudioDeviceCallback(deviceCallback)
        } catch (_: Exception) {
          // Ignore if never registered.
        }
      }
    })

    interruptionChannel = EventChannel(binding.binaryMessenger, INTERRUPTIONS_CHANNEL)
    interruptionChannel.setStreamHandler(object : EventChannel.StreamHandler {
      override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        interruptionSink = events
      }

      override fun onCancel(arguments: Any?) {
        interruptionSink = null
      }
    })

    frameChannel = EventChannel(binding.binaryMessenger, FRAMES_CHANNEL)
    frameChannel.setStreamHandler(object : EventChannel.StreamHandler {
      override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        frameSink = events
      }

      override fun onCancel(arguments: Any?) {
        frameSink = null
        if (!ioExecutor.isShutdown) {
          ioExecutor.execute { stopFrameStreamLocked() }
        }
      }
    })

    hardwarePttChannel = EventChannel(binding.binaryMessenger, HARDWARE_PTT_CHANNEL)
    hardwarePttChannel.setStreamHandler(object : EventChannel.StreamHandler {
      override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        myHardwarePttSink = events
        hardwarePttSink = events
      }

      override fun onCancel(arguments: Any?) {
        if (hardwarePttSink === myHardwarePttSink) {
          hardwarePttSink = null
        }
        myHardwarePttSink = null
      }
    })
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    methodChannel.setMethodCallHandler(null)
    routeChannel.setStreamHandler(null)
    interruptionChannel.setStreamHandler(null)
    frameChannel.setStreamHandler(null)
    hardwarePttChannel.setStreamHandler(null)
    if (hardwarePttSink === myHardwarePttSink) {
      hardwarePttSink = null
    }
    myHardwarePttSink = null
    routeSink = null
    interruptionSink = null
    frameSink = null
    resolvePendingPermission("denied")
    try {
      audioManager.unregisterAudioDeviceCallback(deviceCallback)
    } catch (_: Exception) {
      // Ignore if never registered.
    }
    ioExecutor.execute {
      abortRecordingLocked()
      stopFrameStreamLocked()
      restoreAudioModeAndRoutingIfIdle()
    }
    ioExecutor.shutdown()
  }

  // ---------------------------------------------------------------------------
  // ActivityAware & Runtime Permissions
  // ---------------------------------------------------------------------------

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activityBinding = binding
    currentActivity = binding.activity
    binding.addRequestPermissionsResultListener(this)
  }

  override fun onDetachedFromActivityForConfigChanges() {
    activityBinding?.removeRequestPermissionsResultListener(this)
    activityBinding = null
    currentActivity = null
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    onAttachedToActivity(binding)
  }

  override fun onDetachedFromActivity() {
    activityBinding?.removeRequestPermissionsResultListener(this)
    activityBinding = null
    currentActivity = null
    resolvePendingPermission("denied")
  }

  override fun onRequestPermissionsResult(
    requestCode: Int,
    permissions: Array<out String>,
    grantResults: IntArray,
  ): Boolean {
    if (requestCode != PERMISSION_REQUEST_CODE) {
      return false
    }
    val pending = pendingPermissionResult ?: return false
    pendingPermissionResult = null

    val recordIndex = permissions.indexOf(Manifest.permission.RECORD_AUDIO)
    val granted = if (recordIndex >= 0 && recordIndex < grantResults.size) {
      grantResults[recordIndex] == PackageManager.PERMISSION_GRANTED
    } else {
      ContextCompat.checkSelfPermission(
        appContext,
        Manifest.permission.RECORD_AUDIO,
      ) == PackageManager.PERMISSION_GRANTED
    }
    pending.success(if (granted) "granted" else "denied")
    return true
  }

  private fun resolvePendingPermission(status: String) {
    val pending = pendingPermissionResult ?: return
    pendingPermissionResult = null
    mainHandler.post { pending.success(status) }
  }

  // ---------------------------------------------------------------------------
  // MethodChannel Handler
  // ---------------------------------------------------------------------------

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "checkMicrophonePermission" -> {
        val granted = ContextCompat.checkSelfPermission(
          appContext,
          Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
        result.success(if (granted) "granted" else "denied")
      }
      "requestMicrophonePermission" -> {
        val includeBluetoothConnect = call.argument<Boolean>("includeBluetoothConnect") ?: false
        requestMicrophonePermission(includeBluetoothConnect, result)
      }
      "getAvailableRoutes" -> result.success(queryAvailableRoutes())
      "selectInputRoute" -> {
        val route = call.argument<String>("route") ?: "builtInMic"
        ioExecutor.execute {
          try {
            selectInputRouteLocked(route)
            mainHandler.post { result.success(null) }
          } catch (e: Exception) {
            mainHandler.post {
              result.error("ROUTE_SELECT_FAILED", e.message, null)
            }
          }
        }
      }
      "startRecording" -> {
        val sampleRateHz = call.argument<Int>("sampleRateHz") ?: 16000
        val enableAgc = call.argument<Boolean>("enableAgc") ?: true
        val route = call.argument<String>("route") ?: selectedRoute
        ioExecutor.execute {
          try {
            startRecordingLocked(sampleRateHz, enableAgc, route)
            mainHandler.post { result.success(null) }
          } catch (e: SecurityException) {
            mainHandler.post {
              result.error("PERMISSION_DENIED", e.message, null)
            }
          } catch (e: Exception) {
            mainHandler.post {
              result.error("RECORD_START_FAILED", e.message, null)
            }
          }
        }
      }
      "stopRecording" -> {
        ioExecutor.execute {
          val pcmBytes = stopRecordingLocked()
          mainHandler.post { result.success(pcmBytes) }
        }
      }
      "abortRecording" -> {
        ioExecutor.execute {
          abortRecordingLocked()
          mainHandler.post { result.success(null) }
        }
      }
      "startFrameStream" -> {
        val sampleRateHz = call.argument<Int>("sampleRateHz") ?: 16000
        ioExecutor.execute {
          try {
            val actualRate = startFrameStreamLocked(sampleRateHz)
            mainHandler.post { result.success(actualRate) }
          } catch (e: SecurityException) {
            mainHandler.post {
              result.error("PERMISSION_DENIED", e.message, null)
            }
          } catch (e: Exception) {
            mainHandler.post {
              result.error("FRAME_STREAM_FAILED", e.message, null)
            }
          }
        }
      }
      "stopFrameStream" -> {
        ioExecutor.execute {
          stopFrameStreamLocked()
          mainHandler.post { result.success(null) }
        }
      }
      "extractFlutterAsset" -> {
        val assetKey = call.argument<String>("assetKey")
        val destPath = call.argument<String>("destPath")
        if (assetKey.isNullOrBlank() || destPath.isNullOrBlank()) {
          result.error("INVALID_ARGS", "assetKey and destPath are required.", null)
          return
        }
        ioExecutor.execute {
          try {
            val outcome = extractAssetStreaming(assetKey, destPath)
            mainHandler.post { result.success(outcome) }
          } catch (e: Exception) {
            mainHandler.post {
              result.error("ASSET_EXTRACT_FAILED", e.message, null)
            }
          }
        }
      }
      "getOrCreateTelemetryKey" -> {
        val alias = call.argument<String>("alias") ?: DEFAULT_KEY_ALIAS
        ioExecutor.execute {
          try {
            val key = getOrCreateTelemetryKey(alias)
            mainHandler.post { result.success(key) }
          } catch (e: Exception) {
            mainHandler.post {
              result.error("KEYSTORE_ERROR", e.message, null)
            }
          }
        }
      }
      else -> result.notImplemented()
    }
  }

  private fun requestMicrophonePermission(
    includeBluetoothConnect: Boolean,
    result: MethodChannel.Result,
  ) {
    val permissions = mutableListOf<String>()
    if (ContextCompat.checkSelfPermission(
        appContext,
        Manifest.permission.RECORD_AUDIO,
      ) != PackageManager.PERMISSION_GRANTED
    ) {
      permissions.add(Manifest.permission.RECORD_AUDIO)
    }
    if (includeBluetoothConnect &&
      Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
      ContextCompat.checkSelfPermission(
        appContext,
        Manifest.permission.BLUETOOTH_CONNECT,
      ) != PackageManager.PERMISSION_GRANTED
    ) {
      permissions.add(Manifest.permission.BLUETOOTH_CONNECT)
    }

    if (permissions.isEmpty()) {
      result.success("granted")
      return
    }

    val activity = currentActivity
    if (activity == null) {
      result.success("denied")
      return
    }
    if (pendingPermissionResult != null) {
      result.error(
        "PERMISSION_REQUEST_IN_PROGRESS",
        "Another microphone permission request is already in progress.",
        null,
      )
      return
    }

    pendingPermissionResult = result
    ActivityCompat.requestPermissions(
      activity,
      permissions.toTypedArray(),
      PERMISSION_REQUEST_CODE,
    )
  }

  // ---------------------------------------------------------------------------
  // Audio Capture & Routing (executed serially on ioExecutor)
  // ---------------------------------------------------------------------------

  @SuppressLint("MissingPermission")
  private fun startRecordingLocked(sampleRateHz: Int, enableAgc: Boolean, route: String) {
    if (isRecording.get()) {
      return
    }
    if (ContextCompat.checkSelfPermission(
        appContext,
        Manifest.permission.RECORD_AUDIO,
      ) != PackageManager.PERMISSION_GRANTED
    ) {
      throw SecurityException("RECORD_AUDIO permission is not granted.")
    }

    selectedRoute = route
    requestAudioFocus()
    applyInputRouteIfActive(route)

    val minBuffer = AudioRecord.getMinBufferSize(
      sampleRateHz,
      AudioFormat.CHANNEL_IN_MONO,
      AudioFormat.ENCODING_PCM_16BIT,
    )
    val bufferSize = maxOf(minBuffer * 2, sampleRateHz)
    val recorder = AudioRecord(
      MediaRecorder.AudioSource.VOICE_RECOGNITION,
      sampleRateHz,
      AudioFormat.CHANNEL_IN_MONO,
      AudioFormat.ENCODING_PCM_16BIT,
      bufferSize,
    )
    if (recorder.state != AudioRecord.STATE_INITIALIZED) {
      recorder.release()
      abandonAudioFocus()
      restoreAudioModeAndRoutingIfIdle()
      throw IllegalStateException("AudioRecord failed to initialize.")
    }

    findPreferredInputDevice(route)?.let { recorder.setPreferredDevice(it) }

    if (enableAgc && AutomaticGainControl.isAvailable()) {
      activeAgc = AutomaticGainControl.create(recorder.audioSessionId)?.apply {
        enabled = true
      }
    }

    val output = ByteArrayOutputStream(bufferSize * 4)
    recordedPcmBytes = output
    activeRecorder = recorder
    isRecording.set(true)
    recorder.startRecording()

    recordingThread = Thread({
      val chunk = ByteArray(2048)
      while (isRecording.get()) {
        val read = recorder.read(chunk, 0, chunk.size)
        if (read > 0) {
          synchronized(output) {
            output.write(chunk, 0, read)
          }
        } else if (read < 0) {
          emitInterruption("systemError", "AudioRecord read error: $read")
          break
        }
      }
    }, "va_ptt_record").apply { start() }
  }

  private fun stopRecordingLocked(): ByteArray {
    if (!isRecording.compareAndSet(true, false)) {
      return ByteArray(0)
    }
    val thread = recordingThread
    recordingThread = null
    val recorder = activeRecorder
    activeRecorder = null
    val agc = activeAgc
    activeAgc = null
    val output = recordedPcmBytes
    recordedPcmBytes = null

    try {
      recorder?.stop()
    } catch (_: Exception) {
    }
    try {
      thread?.join(1000)
    } catch (_: InterruptedException) {
    }
    agc?.release()
    if (thread == null || !thread.isAlive) {
      recorder?.release()
    }
    abandonAudioFocus()
    restoreAudioModeAndRoutingIfIdle()

    return if (output != null) {
      synchronized(output) { output.toByteArray() }
    } else {
      ByteArray(0)
    }
  }

  private fun abortRecordingLocked() {
    isRecording.set(false)
    val thread = recordingThread
    recordingThread = null
    val recorder = activeRecorder
    activeRecorder = null
    val agc = activeAgc
    activeAgc = null
    recordedPcmBytes = null

    try {
      recorder?.stop()
    } catch (_: Exception) {
    }
    try {
      thread?.join(1000)
    } catch (_: InterruptedException) {
    }
    agc?.release()
    if (thread == null || !thread.isAlive) {
      recorder?.release()
    }
    abandonAudioFocus()
    restoreAudioModeAndRoutingIfIdle()
  }

  @SuppressLint("MissingPermission")
  private fun startFrameStreamLocked(sampleRateHz: Int): Int {
    if (isStreaming.get()) {
      return activeStreamRecorder?.sampleRate ?: sampleRateHz
    }
    if (ContextCompat.checkSelfPermission(
        appContext,
        Manifest.permission.RECORD_AUDIO,
      ) != PackageManager.PERMISSION_GRANTED
    ) {
      throw SecurityException("RECORD_AUDIO permission is not granted.")
    }

    applyInputRouteIfActive(selectedRoute)

    val minBuffer = AudioRecord.getMinBufferSize(
      sampleRateHz,
      AudioFormat.CHANNEL_IN_MONO,
      AudioFormat.ENCODING_PCM_16BIT,
    )
    val bufferSize = maxOf(minBuffer * 2, sampleRateHz)
    val recorder = AudioRecord(
      MediaRecorder.AudioSource.VOICE_RECOGNITION,
      sampleRateHz,
      AudioFormat.CHANNEL_IN_MONO,
      AudioFormat.ENCODING_PCM_16BIT,
      bufferSize,
    )
    if (recorder.state != AudioRecord.STATE_INITIALIZED) {
      recorder.release()
      restoreAudioModeAndRoutingIfIdle()
      throw IllegalStateException("AudioRecord frame stream failed to initialize.")
    }

    findPreferredInputDevice(selectedRoute)?.let { recorder.setPreferredDevice(it) }

    activeStreamRecorder = recorder
    isStreaming.set(true)
    recorder.startRecording()

    streamingThread = Thread({
      val chunk = ByteArray(4096)
      while (isStreaming.get()) {
        val read = recorder.read(chunk, 0, chunk.size)
        if (read > 0) {
          val copy = chunk.copyOf(read)
          if (frameSink != null) {
            mainHandler.post { frameSink?.success(copy) }
          }
        } else if (read < 0) {
          break
        }
      }
    }, "va_wake_stream").apply { start() }

    return recorder.sampleRate
  }

  private fun stopFrameStreamLocked() {
    if (!isStreaming.compareAndSet(true, false)) {
      return
    }
    val thread = streamingThread
    streamingThread = null
    val recorder = activeStreamRecorder
    activeStreamRecorder = null

    try {
      recorder?.stop()
    } catch (_: Exception) {
    }
    try {
      thread?.join(1000)
    } catch (_: InterruptedException) {
    }
    if (thread == null || !thread.isAlive) {
      recorder?.release()
    }
    restoreAudioModeAndRoutingIfIdle()
  }

  private fun queryAvailableRoutes(): List<String> {
    val routes = LinkedHashSet<String>()
    val devices = audioManager.getDevices(AudioManager.GET_DEVICES_INPUTS)
    for (device in devices) {
      val type = device.type
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
        type == AudioDeviceInfo.TYPE_BLE_HEADSET
      ) {
        routes.add("bluetoothLeHeadset")
      } else {
        when (type) {
          AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> routes.add("bluetoothHeadset")
          AudioDeviceInfo.TYPE_WIRED_HEADSET,
          AudioDeviceInfo.TYPE_USB_HEADSET -> routes.add("wiredHeadset")
          AudioDeviceInfo.TYPE_BUILTIN_MIC -> routes.add("builtInMic")
        }
      }
    }
    if (routes.isEmpty()) {
      routes.add("builtInMic")
    }
    return routes.toList()
  }

  private fun findPreferredInputDevice(route: String): AudioDeviceInfo? {
    val devices = audioManager.getDevices(AudioManager.GET_DEVICES_INPUTS)
    return when (route) {
      "bluetoothLeHeadset" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BLE_HEADSET }
      } else {
        null
      }
      "bluetoothHeadset" -> devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
      "wiredHeadset" -> devices.firstOrNull {
        it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
          it.type == AudioDeviceInfo.TYPE_USB_HEADSET
      }
      else -> devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_MIC }
    }
  }

  private fun selectInputRouteLocked(route: String) {
    if (route != "builtInMic" && !queryAvailableRoutes().contains(route)) {
      throw IllegalStateException("Audio input route '$route' is not available.")
    }
    selectedRoute = route
    if (isRecording.get() || isStreaming.get()) {
      val applied = applyInputRouteIfActive(route)
      if (!applied && route != "builtInMic") {
        throw IllegalStateException("Failed to activate audio route '$route'.")
      }
      findPreferredInputDevice(route)?.let { device ->
        activeRecorder?.setPreferredDevice(device)
        activeStreamRecorder?.setPreferredDevice(device)
      }
    } else if (route == "builtInMic") {
      restoreAudioModeAndRoutingIfIdle()
    }
  }

  @Suppress("DEPRECATION")
  private fun applyInputRouteIfActive(route: String): Boolean {
    val isBluetooth = route == "bluetoothHeadset" || route == "bluetoothLeHeadset"
    if (isBluetooth) {
      if (previousAudioMode == null) {
        previousAudioMode = audioManager.mode
        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
      }
    } else {
      restoreAudioModeAndRoutingNow()
    }

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      val target = when (route) {
        "bluetoothLeHeadset" -> audioManager.availableCommunicationDevices
          .firstOrNull { it.type == AudioDeviceInfo.TYPE_BLE_HEADSET }
        "bluetoothHeadset" -> audioManager.availableCommunicationDevices
          .firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
        "wiredHeadset" -> audioManager.availableCommunicationDevices
          .firstOrNull {
            it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
              it.type == AudioDeviceInfo.TYPE_USB_HEADSET
          }
        else -> null
      }
      return if (target != null) {
        audioManager.setCommunicationDevice(target)
      } else if (route == "builtInMic") {
        audioManager.clearCommunicationDevice()
        true
      } else {
        false
      }
    }

    return when (route) {
      "bluetoothHeadset", "bluetoothLeHeadset" -> {
        audioManager.startBluetoothSco()
        audioManager.isBluetoothScoOn = true
        true
      }
      else -> {
        audioManager.stopBluetoothSco()
        audioManager.isBluetoothScoOn = false
        true
      }
    }
  }

  private fun restoreAudioModeAndRoutingIfIdle() {
    if (isRecording.get() || isStreaming.get()) {
      return
    }
    restoreAudioModeAndRoutingNow()
  }

  @Suppress("DEPRECATION")
  private fun restoreAudioModeAndRoutingNow() {
    val savedMode = previousAudioMode ?: return
    previousAudioMode = null
    try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        audioManager.clearCommunicationDevice()
      } else {
        audioManager.stopBluetoothSco()
        audioManager.isBluetoothScoOn = false
      }
      audioManager.mode = savedMode
    } catch (_: Exception) {
      // Best-effort restoration.
    }
  }

  private fun requestAudioFocus() {
    val attrs = AudioAttributes.Builder()
      .setUsage(AudioAttributes.USAGE_ASSISTANT)
      .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
      .build()
    val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
      .setAudioAttributes(attrs)
      .setOnAudioFocusChangeListener(focusListener, mainHandler)
      .build()
    audioFocusRequest = request
    audioManager.requestAudioFocus(request)
  }

  private fun abandonAudioFocus() {
    val request = audioFocusRequest ?: return
    audioFocusRequest = null
    audioManager.abandonAudioFocusRequest(request)
  }

  private fun emitAvailableRoutes() {
    if (routeSink == null) {
      return
    }
    val routes = queryAvailableRoutes()
    mainHandler.post { routeSink?.success(routes) }
  }

  private fun emitInterruption(reason: String, message: String) {
    if (interruptionSink == null) {
      return
    }
    val payload = mapOf("reason" to reason, "message" to message)
    mainHandler.post { interruptionSink?.success(payload) }
  }

  private fun extractAssetStreaming(assetKey: String, destPath: String): Map<String, Any> {
    val lookupKey = flutterAssets.getAssetFilePathByName(assetKey)
    val destFile = File(destPath)
    destFile.parentFile?.mkdirs()

    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(1024 * 1024) // 1 MiB fixed buffer (zero-OOM).
    var totalBytes = 0L

    appContext.assets.open(lookupKey).use { input ->
      FileOutputStream(destFile, false).use { output ->
        while (true) {
          val read = input.read(buffer)
          if (read < 0) break
          if (read == 0) continue
          output.write(buffer, 0, read)
          digest.update(buffer, 0, read)
          totalBytes += read
        }
        output.fd.sync()
      }
    }

    val shaHex = digest.digest().joinToString("") { "%02x".format(it) }
    return mapOf(
      "bytesWritten" to totalBytes,
      "sha256" to shaHex,
    )
  }

  private fun getOrCreateTelemetryKey(alias: String): String = synchronized(keystoreLock) {
    val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val secretKey = getOrCreateKeystoreSecretKey(alias)
    val storedCipher = prefs.getString("${alias}_cipher", null)
    val storedIv = prefs.getString("${alias}_iv", null)

    if (storedCipher != null && storedIv != null) {
      val cipher = Cipher.getInstance("AES/GCM/NoPadding")
      val iv = Base64.decode(storedIv, Base64.NO_WRAP)
      cipher.init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(128, iv))
      val plain = cipher.doFinal(Base64.decode(storedCipher, Base64.NO_WRAP))
      return String(plain, Charsets.UTF_8)
    }

    val rawBytes = ByteArray(32)
    SecureRandom().nextBytes(rawBytes)
    val generatedHex = rawBytes.joinToString("") { "%02x".format(it) }

    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    cipher.init(Cipher.ENCRYPT_MODE, secretKey)
    val encrypted = cipher.doFinal(generatedHex.toByteArray(Charsets.UTF_8))

    val committed = prefs.edit()
      .putString("${alias}_cipher", Base64.encodeToString(encrypted, Base64.NO_WRAP))
      .putString("${alias}_iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
      .commit()
    if (!committed) {
      throw IllegalStateException("Failed to commit wrapped telemetry key to SharedPreferences.")
    }

    return generatedHex
  }

  private fun getOrCreateKeystoreSecretKey(alias: String): SecretKey {
    val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
    val existing = ks.getKey(alias, null)
    if (existing is SecretKey) {
      return existing
    }
    val keyGenerator = KeyGenerator.getInstance(
      KeyProperties.KEY_ALGORITHM_AES,
      KEYSTORE_PROVIDER,
    )
    val spec = KeyGenParameterSpec.Builder(
      alias,
      KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
    )
      .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
      .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
      .setKeySize(256)
      .build()
    keyGenerator.init(spec)
    return keyGenerator.generateKey()
  }
}
