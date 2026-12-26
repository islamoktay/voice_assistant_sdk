import AVFoundation
import CryptoKit
import Flutter
import Foundation
import MediaPlayer
import Security

/// Flutter plugin bridging iOS AVAudioEngine 16 kHz PCM capture,
/// AVAudioSession BT/BLE/wired routing and interruption notifications, headset
/// PTT toggle events, microphone permission requests, zero-OOM streaming asset
/// extraction, and Keychain encryption keys.
public class VoiceAssistantFlutterPlugin: NSObject, FlutterPlugin {
  private static let methodChannelName = "voice_assistant_flutter/platform"
  private static let routesChannelName = "voice_assistant_flutter/audio_routes"
  private static let interruptionsChannelName = "voice_assistant_flutter/audio_interruptions"
  private static let framesChannelName = "voice_assistant_flutter/audio_frames"
  private static let hardwarePttChannelName = "voice_assistant_flutter/hardware_ptt"
  private static let defaultSampleRate: Double = 16000.0
  private static let defaultKeyAlias = "voice_assistant_telemetry_key_v1"

  private let registrar: FlutterPluginRegistrar
  private let ioQueue = DispatchQueue(label: "com.voiceassistant.flutter.io")
  private let audioEngine = AVAudioEngine()
  private var pcmBuffer = Data()
  private let audioLock = NSLock()
  private var isRecording = false
  private var isStreaming = false
  private var tapInstalled = false
  private var activeEnableAgc = true
  private var activeSampleRate: Double = defaultSampleRate
  private var selectedRoute: String = "builtInMic"
  private var routeSink: FlutterEventSink?
  private var interruptionSink: FlutterEventSink?
  private var frameSink: FlutterEventSink?
  private var hardwarePttSink: FlutterEventSink?
  private var observersRegistered = false
  private var remoteCommandTarget: Any?
  private var remotePttActive = false
  private var isReconfiguring = false

  init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
    super.init()
  }

  deinit {
    cleanupResources()
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    cleanupResources()
  }

  private func cleanupResources() {
    NotificationCenter.default.removeObserver(self)
    observersRegistered = false
    removeRemotePttCommands()
    audioLock.lock()
    isRecording = false
    isStreaming = false
    pcmBuffer.removeAll(keepingCapacity: false)
    audioLock.unlock()
    teardownAudioTap()
    routeSink = nil
    interruptionSink = nil
    frameSink = nil
    hardwarePttSink = nil
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = VoiceAssistantFlutterPlugin(registrar: registrar)
    let methodChannel = FlutterMethodChannel(
      name: methodChannelName,
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(instance, channel: methodChannel)

    let routeChannel = FlutterEventChannel(
      name: routesChannelName,
      binaryMessenger: registrar.messenger()
    )
    routeChannel.setStreamHandler(SimpleStreamHandler(
      onListen: { [weak instance] sink in
        guard let instance = instance else { return }
        instance.routeSink = sink
        instance.registerAudioObservers()
        instance.emitAvailableRoutes()
      },
      onCancel: { [weak instance] in
        instance?.routeSink = nil
      }
    ))

    let interruptionChannel = FlutterEventChannel(
      name: interruptionsChannelName,
      binaryMessenger: registrar.messenger()
    )
    interruptionChannel.setStreamHandler(SimpleStreamHandler(
      onListen: { [weak instance] sink in
        guard let instance = instance else { return }
        instance.interruptionSink = sink
        instance.registerAudioObservers()
      },
      onCancel: { [weak instance] in
        instance?.interruptionSink = nil
      }
    ))

    let frameChannel = FlutterEventChannel(
      name: framesChannelName,
      binaryMessenger: registrar.messenger()
    )
    frameChannel.setStreamHandler(SimpleStreamHandler(
      onListen: { [weak instance] sink in
        instance?.frameSink = sink
      },
      onCancel: { [weak instance] in
        guard let instance = instance else { return }
        instance.frameSink = nil
        instance.stopFrameStream()
      }
    ))

    let pttChannel = FlutterEventChannel(
      name: hardwarePttChannelName,
      binaryMessenger: registrar.messenger()
    )
    pttChannel.setStreamHandler(SimpleStreamHandler(
      onListen: { [weak instance] sink in
        guard let instance = instance else { return }
        instance.hardwarePttSink = sink
        instance.configureRemotePttCommands()
      },
      onCancel: { [weak instance] in
        guard let instance = instance else { return }
        instance.hardwarePttSink = nil
        instance.removeRemotePttCommands()
      }
    ))
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "checkMicrophonePermission":
      switch AVAudioSession.sharedInstance().recordPermission {
      case .granted: result("granted")
      case .denied: result("denied")
      default: result("unknown")
      }
    case "requestMicrophonePermission":
      AVAudioSession.sharedInstance().requestRecordPermission { granted in
        DispatchQueue.main.async {
          result(granted ? "granted" : "denied")
        }
      }
    case "getAvailableRoutes":
      ensurePlayAndRecordCategoryForDiscovery()
      result(queryAvailableRoutes())
    case "selectInputRoute":
      let route = args?["route"] as? String ?? "builtInMic"
      do {
        try selectInputRoute(route)
        result(nil)
      } catch {
        result(FlutterError(code: "ROUTE_SELECT_FAILED", message: error.localizedDescription, details: nil))
      }
    case "startRecording":
      let route = args?["route"] as? String ?? selectedRoute
      let enableAgc = args?["enableAgc"] as? Bool ?? true
      let sampleRateHz = (args?["sampleRateHz"] as? NSNumber)?.doubleValue ?? Self.defaultSampleRate
      if AVAudioSession.sharedInstance().recordPermission == .denied {
        result(FlutterError(code: "PERMISSION_DENIED", message: "Microphone permission is denied.", details: nil))
        return
      }
      do {
        try startRecording(route: route, enableAgc: enableAgc, sampleRateHz: sampleRateHz)
        result(nil)
      } catch {
        result(FlutterError(code: "RECORD_START_FAILED", message: error.localizedDescription, details: nil))
      }
    case "stopRecording":
      result(FlutterStandardTypedData(bytes: stopRecording()))
    case "abortRecording":
      abortRecording()
      result(nil)
    case "startFrameStream":
      let sampleRateHz = (args?["sampleRateHz"] as? NSNumber)?.doubleValue ?? Self.defaultSampleRate
      if AVAudioSession.sharedInstance().recordPermission == .denied {
        result(FlutterError(code: "PERMISSION_DENIED", message: "Microphone permission is denied.", details: nil))
        return
      }
      do {
        try startFrameStream(sampleRateHz: sampleRateHz)
        result(Int(sampleRateHz))
      } catch {
        result(FlutterError(code: "FRAME_STREAM_FAILED", message: error.localizedDescription, details: nil))
      }
    case "stopFrameStream":
      stopFrameStream()
      result(nil)
    case "extractFlutterAsset":
      guard let assetKey = args?["assetKey"] as? String,
            let destPath = args?["destPath"] as? String else {
        result(FlutterError(code: "INVALID_ARGS", message: "assetKey and destPath are required.", details: nil))
        return
      }
      ioQueue.async { [weak self] in
        guard let self = self else {
          DispatchQueue.main.async {
            result(FlutterError(code: "DISPOSED", message: "Plugin detached.", details: nil))
          }
          return
        }
        do {
          let payload = try self.extractAssetStreaming(assetKey: assetKey, destPath: destPath)
          DispatchQueue.main.async { result(payload) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "ASSET_EXTRACT_FAILED", message: error.localizedDescription, details: nil))
          }
        }
      }
    case "getOrCreateTelemetryKey":
      let alias = args?["alias"] as? String ?? Self.defaultKeyAlias
      ioQueue.async { [weak self] in
        guard let self = self else {
          DispatchQueue.main.async {
            result(FlutterError(code: "DISPOSED", message: "Plugin detached.", details: nil))
          }
          return
        }
        do {
          let key = try self.getOrCreateTelemetryKey(alias: alias)
          DispatchQueue.main.async { result(key) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "KEYCHAIN_ERROR", message: error.localizedDescription, details: nil))
          }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Ensures `.playAndRecord` is set before querying `availableInputs` so
  /// Bluetooth/wired headsets are visible even prior to the first recording.
  private func ensurePlayAndRecordCategoryForDiscovery() {
    let session = AVAudioSession.sharedInstance()
    if session.category != .playAndRecord {
      try? session.setCategory(
        .playAndRecord,
        mode: activeEnableAgc ? .voiceChat : .measurement,
        options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
      )
    }
  }

  private func configureAudioSession(enableAgc: Bool, targetSampleRate: Double) throws {
    let session = AVAudioSession.sharedInstance()
    let mode: AVAudioSession.Mode = enableAgc ? .voiceChat : .measurement
    try session.setCategory(
      .playAndRecord,
      mode: mode,
      options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
    )
    try session.setPreferredSampleRate(targetSampleRate)
    try session.setActive(true)
  }

  /// Installs a single shared bus-0 tap that feeds both PTT recording and
  /// wake-word frame streaming so concurrent stop/start calls never clobber
  /// each other's audio tap.
  private func ensureAudioTapInstalled(targetSampleRate: Double) throws {
    if tapInstalled && audioEngine.isRunning && activeSampleRate == targetSampleRate {
      return
    }
    if tapInstalled {
      audioEngine.inputNode.removeTap(onBus: 0)
      audioEngine.stop()
      tapInstalled = false
    }

    let inputNode = audioEngine.inputNode
    let inputFormat = inputNode.outputFormat(forBus: 0)
    guard inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 else {
      throw NSError(
        domain: "VoiceAssistant",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Invalid audio input format (sampleRate=\(inputFormat.sampleRate), channels=\(inputFormat.channelCount))."]
      )
    }
    guard let targetFormat = AVAudioFormat(
      commonFormat: .pcmFormatInt16,
      sampleRate: targetSampleRate,
      channels: 1,
      interleaved: true
    ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
      throw NSError(
        domain: "VoiceAssistant",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Failed to configure PCM16 converter."]
      )
    }

    inputNode.removeTap(onBus: 0)
    inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
      guard let self = self else { return }
      self.audioLock.lock()
      let shouldRecord = self.isRecording
      let shouldStream = self.isStreaming
      self.audioLock.unlock()

      if !shouldRecord && !shouldStream { return }
      guard let data = Self.convertToPcm16Data(
        buffer: buffer,
        converter: converter,
        targetFormat: targetFormat
      ) else {
        return
      }

      if shouldRecord {
        self.audioLock.lock()
        if self.isRecording {
          self.pcmBuffer.append(data)
        }
        self.audioLock.unlock()
      }
      if shouldStream {
        DispatchQueue.main.async { [weak self] in
          self?.frameSink?(FlutterStandardTypedData(bytes: data))
        }
      }
    }

    audioEngine.prepare()
    try audioEngine.start()
    activeSampleRate = targetSampleRate
    tapInstalled = true
  }

  private func teardownAudioTap() {
    if tapInstalled {
      audioEngine.inputNode.removeTap(onBus: 0)
      audioEngine.stop()
      tapInstalled = false
      try? AVAudioSession.sharedInstance().setActive(
        false,
        options: .notifyOthersOnDeactivation
      )
    }
  }

  private func teardownAudioTapIfIdle() {
    audioLock.lock()
    let stillActive = isRecording || isStreaming
    audioLock.unlock()
    if stillActive {
      return
    }
    teardownAudioTap()
  }

  private func startRecording(route: String, enableAgc: Bool, sampleRateHz: Double) throws {
    audioLock.lock()
    if isRecording {
      audioLock.unlock()
      return
    }
    pcmBuffer.removeAll(keepingCapacity: true)
    audioLock.unlock()

    registerAudioObservers()
    activeEnableAgc = enableAgc
    selectedRoute = route

    // Configure session and select preferred input BEFORE starting AVAudioEngine
    // so changing input route does not immediately fire a configuration change.
    try configureAudioSession(enableAgc: enableAgc, targetSampleRate: sampleRateHz)
    try? applyInputRoute(route)
    try ensureAudioTapInstalled(targetSampleRate: sampleRateHz)

    audioLock.lock()
    isRecording = true
    audioLock.unlock()
  }

  private func stopRecording() -> Data {
    audioLock.lock()
    guard isRecording else {
      audioLock.unlock()
      return Data()
    }
    isRecording = false
    remotePttActive = false
    let data = pcmBuffer
    pcmBuffer.removeAll(keepingCapacity: false)
    audioLock.unlock()

    teardownAudioTapIfIdle()
    return data
  }

  private func abortRecording() {
    audioLock.lock()
    isRecording = false
    remotePttActive = false
    pcmBuffer.removeAll(keepingCapacity: false)
    audioLock.unlock()

    teardownAudioTapIfIdle()
  }

  private func startFrameStream(sampleRateHz: Double) throws {
    audioLock.lock()
    if isStreaming {
      audioLock.unlock()
      return
    }
    audioLock.unlock()

    registerAudioObservers()
    try configureAudioSession(enableAgc: activeEnableAgc, targetSampleRate: sampleRateHz)
    try? applyInputRoute(selectedRoute)
    try ensureAudioTapInstalled(targetSampleRate: sampleRateHz)

    audioLock.lock()
    isStreaming = true
    audioLock.unlock()
  }

  private func stopFrameStream() {
    audioLock.lock()
    guard isStreaming else {
      audioLock.unlock()
      return
    }
    isStreaming = false
    audioLock.unlock()

    teardownAudioTapIfIdle()
  }

  private func restartTapIfActive() {
    audioLock.lock()
    let active = isRecording || isStreaming
    let sampleRate = activeSampleRate
    audioLock.unlock()
    guard active, !isReconfiguring else { return }

    isReconfiguring = true
    defer { isReconfiguring = false }
    do {
      try configureAudioSession(enableAgc: activeEnableAgc, targetSampleRate: sampleRate)
      try? applyInputRoute(selectedRoute)
      if tapInstalled {
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        tapInstalled = false
      }
      try ensureAudioTapInstalled(targetSampleRate: sampleRate)
    } catch {
      let payload: [String: Any] = [
        "reason": "hardwareDisconnect",
        "message": "Failed to recover audio engine after route/config change: \(error.localizedDescription)",
      ]
      DispatchQueue.main.async { [weak self] in
        self?.interruptionSink?(payload)
      }
    }
  }

  private static func convertToPcm16Data(
    buffer: AVAudioPCMBuffer,
    converter: AVAudioConverter,
    targetFormat: AVAudioFormat
  ) -> Data? {
    let sourceRate = buffer.format.sampleRate
    guard sourceRate > 0 && buffer.frameLength > 0 else {
      return nil
    }
    let ratio = targetFormat.sampleRate / sourceRate
    guard ratio.isFinite && ratio > 0 else {
      return nil
    }
    let outFrames = AVAudioFrameCount(max(1, Int(Double(buffer.frameLength) * ratio) + 16))
    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else {
      return nil
    }
    var supplied = false
    var error: NSError?
    let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
      if supplied {
        outStatus.pointee = .noDataNow
        return nil
      }
      supplied = true
      outStatus.pointee = .haveData
      return buffer
    }
    guard status != .error, error == nil, let channelData = outBuffer.int16ChannelData else {
      return nil
    }
    let byteCount = Int(outBuffer.frameLength) * MemoryLayout<Int16>.size
    return Data(bytes: channelData[0], count: byteCount)
  }

  private func queryAvailableRoutes() -> [String] {
    var routes: [String] = []
    let inputs = AVAudioSession.sharedInstance().availableInputs ?? []
    for input in inputs {
      switch input.portType {
      case .bluetoothLE:
        if !routes.contains("bluetoothLeHeadset") { routes.append("bluetoothLeHeadset") }
      case .bluetoothHFP:
        if !routes.contains("bluetoothHeadset") { routes.append("bluetoothHeadset") }
      case .headsetMic, .usbAudio:
        if !routes.contains("wiredHeadset") { routes.append("wiredHeadset") }
      case .builtInMic:
        if !routes.contains("builtInMic") { routes.append("builtInMic") }
      default:
        break
      }
    }
    if routes.isEmpty {
      routes.append("builtInMic")
    }
    return routes
  }

  private func selectInputRoute(_ route: String) throws {
    ensurePlayAndRecordCategoryForDiscovery()
    if route != "builtInMic" && !queryAvailableRoutes().contains(route) {
      throw NSError(
        domain: "VoiceAssistant",
        code: 10,
        userInfo: [NSLocalizedDescriptionKey: "Audio input route '\(route)' is not available."]
      )
    }
    selectedRoute = route
    try applyInputRoute(route)
  }

  private func applyInputRoute(_ route: String) throws {
    let session = AVAudioSession.sharedInstance()
    let inputs = session.availableInputs ?? []
    let target: AVAudioSessionPortDescription?
    switch route {
    case "bluetoothLeHeadset":
      target = inputs.first { $0.portType == .bluetoothLE }
    case "bluetoothHeadset":
      target = inputs.first { $0.portType == .bluetoothHFP }
    case "wiredHeadset":
      target = inputs.first { $0.portType == .headsetMic || $0.portType == .usbAudio }
    default:
      target = inputs.first { $0.portType == .builtInMic }
    }
    if route != "builtInMic" && target == nil {
      throw NSError(
        domain: "VoiceAssistant",
        code: 11,
        userInfo: [NSLocalizedDescriptionKey: "No matching input port found for route '\(route)'."]
      )
    }
    try session.setPreferredInput(target)
  }

  private func registerAudioObservers() {
    guard !observersRegistered else { return }
    observersRegistered = true
    let nc = NotificationCenter.default
    nc.addObserver(
      self,
      selector: #selector(handleRouteChange(_:)),
      name: AVAudioSession.routeChangeNotification,
      object: nil
    )
    nc.addObserver(
      self,
      selector: #selector(handleInterruption(_:)),
      name: AVAudioSession.interruptionNotification,
      object: nil
    )
    nc.addObserver(
      self,
      selector: #selector(handleEngineConfigurationChange(_:)),
      name: .AVAudioEngineConfigurationChange,
      object: audioEngine
    )
  }

  @objc private func handleRouteChange(_ notification: Notification) {
    emitAvailableRoutes()
  }

  @objc private func handleEngineConfigurationChange(_ notification: Notification) {
    restartTapIfActive()
  }

  @objc private func handleInterruption(_ notification: Notification) {
    guard let info = notification.userInfo,
          let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
      return
    }
    if type == .began {
      audioLock.lock()
      remotePttActive = false
      audioLock.unlock()
      let payload: [String: Any] = [
        "reason": "audioFocusLossTransient",
        "message": "AVAudioSession interruption began.",
      ]
      DispatchQueue.main.async { [weak self] in
        self?.interruptionSink?(payload)
      }
    } else if type == .ended {
      let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
      if options.contains(.shouldResume) {
        restartTapIfActive()
      }
    }
  }

  private func emitAvailableRoutes() {
    let routes = queryAvailableRoutes()
    DispatchQueue.main.async { [weak self] in
      self?.routeSink?(routes)
    }
  }

  private func configureRemotePttCommands() {
    removeRemotePttCommands()
    let commandCenter = MPRemoteCommandCenter.shared()
    commandCenter.togglePlayPauseCommand.isEnabled = true
    remotePttActive = false
    remoteCommandTarget = commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
      guard let self = self else { return .commandFailed }
      self.audioLock.lock()
      self.remotePttActive.toggle()
      let active = self.remotePttActive
      self.audioLock.unlock()
      self.emitHeadsetPttEvent(type: active ? "press" : "release")
      return .success
    }
  }

  private func removeRemotePttCommands() {
    guard let target = remoteCommandTarget else { return }
    MPRemoteCommandCenter.shared().togglePlayPauseCommand.removeTarget(target)
    remoteCommandTarget = nil
    audioLock.lock()
    remotePttActive = false
    audioLock.unlock()
  }

  private func emitHeadsetPttEvent(type: String) {
    let payload: [String: Any] = [
      "source": "bluetooth_headset",
      "type": type,
      "isRepeat": false,
      "timestampMs": Int(Date().timeIntervalSince1970 * 1000.0),
    ]
    DispatchQueue.main.async { [weak self] in
      self?.hardwarePttSink?(payload)
    }
  }

  private func extractAssetStreaming(assetKey: String, destPath: String) throws -> [String: Any] {
    let lookupKey = registrar.lookupKey(forAsset: assetKey)
    guard let bundlePath = Bundle.main.path(forResource: lookupKey, ofType: nil) else {
      throw NSError(domain: "VoiceAssistant", code: 3, userInfo: [NSLocalizedDescriptionKey: "Bundled asset not found: \(assetKey)"])
    }

    let destURL = URL(fileURLWithPath: destPath)
    try FileManager.default.createDirectory(
      at: destURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )

    guard let input = InputStream(fileAtPath: bundlePath),
          let output = OutputStream(toFileAtPath: destPath, append: false) else {
      throw NSError(domain: "VoiceAssistant", code: 4, userInfo: [NSLocalizedDescriptionKey: "Unable to open asset/destination streams."])
    }

    input.open()
    output.open()
    defer {
      input.close()
      output.close()
    }
    if input.streamStatus == .error {
      throw input.streamError ?? NSError(domain: "VoiceAssistant", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to open asset input stream."])
    }
    if output.streamStatus == .error {
      throw output.streamError ?? NSError(domain: "VoiceAssistant", code: 6, userInfo: [NSLocalizedDescriptionKey: "Failed to open destination output stream."])
    }

    let bufferSize = 1024 * 1024 // 1 MiB fixed buffer (zero-OOM).
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    defer { buffer.deallocate() }

    var hasher = SHA256()
    var totalBytes: Int64 = 0

    while true {
      let read = input.read(buffer, maxLength: bufferSize)
      if read < 0 {
        throw input.streamError ?? NSError(domain: "VoiceAssistant", code: 5, userInfo: [NSLocalizedDescriptionKey: "Asset read error."])
      }
      if read == 0 {
        if input.streamStatus == .error {
          throw input.streamError ?? NSError(domain: "VoiceAssistant", code: 5, userInfo: [NSLocalizedDescriptionKey: "Asset read error."])
        }
        break
      }
      hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: read))
      var writtenTotal = 0
      while writtenTotal < read {
        let written = output.write(buffer.advanced(by: writtenTotal), maxLength: read - writtenTotal)
        if written <= 0 {
          throw output.streamError ?? NSError(domain: "VoiceAssistant", code: 6, userInfo: [NSLocalizedDescriptionKey: "Asset write error."])
        }
        writtenTotal += written
      }
      totalBytes += Int64(read)
    }

    let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    return [
      "bytesWritten": totalBytes,
      "sha256": digest,
    ]
  }

  private func getOrCreateTelemetryKey(alias: String) throws -> String {
    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrAccount as String: alias,
      kSecAttrService as String: "com.voiceassistant.telemetry",
    ]
    var readQuery = baseQuery
    readQuery[kSecReturnData as String] = true
    readQuery[kSecMatchLimit as String] = kSecMatchLimitOne

    var item: CFTypeRef?
    let status = SecItemCopyMatching(readQuery as CFDictionary, &item)
    if status == errSecSuccess, let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty {
      return key
    }
    // Fail fast on transient/locked Keychain errors instead of overwriting and
    // permanently destroying the existing SQLCipher encryption key.
    if status != errSecItemNotFound {
      throw NSError(
        domain: "VoiceAssistant",
        code: Int(status),
        userInfo: [NSLocalizedDescriptionKey: "Keychain read failed with OSStatus \(status)."]
      )
    }

    var bytes = [UInt8](repeating: 0, count: 32)
    let rngStatus = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    guard rngStatus == errSecSuccess else {
      throw NSError(domain: "VoiceAssistant", code: Int(rngStatus), userInfo: [NSLocalizedDescriptionKey: "SecRandomCopyBytes failed."])
    }
    let hexKey = bytes.map { String(format: "%02x", $0) }.joined()
    let data = Data(hexKey.utf8)

    var addQuery = baseQuery
    addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    addQuery[kSecValueData as String] = data

    // Use identifying attributes only when deleting any stale entry.
    SecItemDelete(baseQuery as CFDictionary)
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    guard addStatus == errSecSuccess else {
      throw NSError(domain: "VoiceAssistant", code: Int(addStatus), userInfo: [NSLocalizedDescriptionKey: "SecItemAdd failed with OSStatus \(addStatus)."])
    }
    return hexKey
  }
}

private final class SimpleStreamHandler: NSObject, FlutterStreamHandler {
  private let onListenCallback: (FlutterEventSink?) -> Void
  private let onCancelCallback: () -> Void

  init(onListen: @escaping (FlutterEventSink?) -> Void, onCancel: @escaping () -> Void) {
    onListenCallback = onListen
    onCancelCallback = onCancel
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    onListenCallback(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    onCancelCallback()
    return nil
  }
}
