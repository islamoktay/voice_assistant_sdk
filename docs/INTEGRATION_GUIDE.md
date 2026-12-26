# Integration Guide — Using `voice_assistant_sdk` in Another Flutter App

Complete, end-to-end guide for integrating `voice_assistant_sdk` into an external Flutter application. For a shorter minimal snippet, see [`QUICKSTART.md`](QUICKSTART.md). For field rollout readiness, see [`PILOT_CHECKLIST.md`](PILOT_CHECKLIST.md). For a full runnable example app, see [`examples/airline_crew_demo`](../examples/airline_crew_demo).

---

## 1. Architecture & Package Selection

Choose only the packages your host app needs:

| Package | Required? | Purpose |
| --- | --- | --- |
| `voice_assistant_core` | Yes | Pure-Dart orchestrator (`VoiceAssistantSdk`), contracts (`ActionRegistry`, `ModelProvider`, `EntityResolver`, `PiiRedactor`, `AudioInputAdapter`, `TelemetryStore`), `VoiceLogger` / `VoiceLogBuffer`, `VoiceStageTimings`, `CancellableEngine`, `SchemaGbnfCompiler`, `Tier1IntentRouter`, `TurkishSuffixStemmer`, `FuzzyCatalogEntityResolver`, `OtaModelUpdater`, `LayeredModelProvider`, `RollbackWatchdog` + `FileRollbackStateStore`. |
| `voice_assistant_flutter` | Recommended | Flutter plugin (`Android` Kotlin + `iOS` Swift): `VoiceAssistantController`, `PushToTalkButton`, localized HITL widgets (`VoiceAssistantStrings.english()` / `.turkish()`), `PlatformAudioInputAdapter` + `MethodChannelAudioInputBackend`, `PttHardwareTrigger`, `WakeWordTrigger` + `MethodChannelWakeWordAudioSource`, zero-OOM `AssetBundleModelProvider`, `SqlCipherTelemetryStore` + `PlatformTelemetryKeyProvider`. |
| `voice_assistant_sqlcipher` | Optional | Opt-in Flutter plugin implementing `EncryptedTelemetryDatabase` via native SQLCipher (`PlatformSqlCipherDatabase`) so apps without telemetry avoid the SQLCipher binary size. |
| `voice_assistant_native` | Optional | Flutter FFI plugin wrapping stock `llama.cpp`, `whisper.cpp`, and Silero VAD via `NativeEngineBundle` on a shared background `Isolate` with per-request cooperative abort flags and context-overflow guards. |

### `pubspec.yaml` Setup

All three packages use Dart Pub workspace resolution (`resolution: workspace`, `publish_to: none`). When your app lives **outside** this repository, include `dependency_overrides` for `voice_assistant_core`:

```yaml
# Option A: local checkout (path)
dependencies:
  flutter:
    sdk: flutter
  voice_assistant_core:
    path: ../voice_assistant_sdk/packages/voice_assistant_core
  voice_assistant_flutter:
    path: ../voice_assistant_sdk/packages/voice_assistant_flutter
  voice_assistant_native:
    path: ../voice_assistant_sdk/packages/voice_assistant_native

dependency_overrides:
  voice_assistant_core:
    path: ../voice_assistant_sdk/packages/voice_assistant_core
```

```yaml
# Option B: git dependency (pin to a commit SHA or tag for reproducible builds)
dependencies:
  flutter:
    sdk: flutter
  voice_assistant_core:
    git:
      url: https://github.com/islamoktay/voice_assistant_sdk.git
      path: packages/voice_assistant_core
      ref: main
  voice_assistant_flutter:
    git:
      url: https://github.com/islamoktay/voice_assistant_sdk.git
      path: packages/voice_assistant_flutter
      ref: main
  voice_assistant_native:
    git:
      url: https://github.com/islamoktay/voice_assistant_sdk.git
      path: packages/voice_assistant_native
      ref: main

dependency_overrides:
  voice_assistant_core:
    git:
      url: https://github.com/islamoktay/voice_assistant_sdk.git
      path: packages/voice_assistant_core
      ref: main
```

Always run `flutter pub get` (not `dart pub get`).

---

## 2. Bundling Models & Native Runtimes Inside the App Binary

Everything ships **inside your app binary (APK/IPA)** — zero MDM, zero runtime internet downloads, and zero custom C++ asset-loader forks. Models stay out of git and are fetched/built at release time.

### Step A — Bundle Model Weights (`AssetBundleModelProvider`)

1. Fetch the open-source models into your host app's gitignored `assets/models/` directory:

   ```bash
   ./scripts/fetch_models.sh --dir ../your_app/assets/models
   ```

   This downloads:

   | Artifact | File | Size (approx.) | Notes |
   | --- | --- | --- | --- |
   | LLM weights | `qwen3-0.6b-q4_k_m.gguf` | ~378 MB | Qwen3 0.6B `Q4_K_M`, always run with `disableThinkingMode: true` |
   | STT weights | `ggml-base.bin` (or `ggml-tiny.bin` via `--whisper tiny`) | ~141 MB / ~75 MB | Multilingual Whisper (`task="transcribe"` enforced) |
   | VAD weights | `ggml-silero-v5.1.2.bin` | ~864 KB | Silero VAD v5.1.2 (trims leading/trailing silence) |

2. Add `assets/models/` to your host app's `.gitignore` and declare the files in `pubspec.yaml`:

   ```yaml
   flutter:
     assets:
       - assets/models/qwen3-0.6b-q4_k_m.gguf
       - assets/models/ggml-base.bin
       - assets/models/ggml-silero-v5.1.2.bin
   ```

3. On Android, prevent Gradle from recompressing quantized weights in `android/app/build.gradle`:

   ```groovy
   android {
       aaptOptions {
           noCompress += ["gguf", "bin", "onnx"]
       }
   }
   ```

4. Wire `AssetBundleModelProvider` using `getApplicationSupportDirectory` (from `path_provider`). On first launch it streams each file once to local app storage with atomic rename + SHA-256 verification and emits progress updates; subsequent launches hit `.provisioned.json` immediately without re-copying.

   ```dart
   import 'dart:io';

   import 'package:path_provider/path_provider.dart';
   import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

   ModelProvider buildModelProvider({
     void Function(ModelProvisioningProgress progress)? onProgress,
   }) {
     return AssetBundleModelProvider(
       spec: const AssetModelBundleSpec(
         bundleVersion: 'v1.0.0', // Bump to upgrade models & prune old versions.
         stt: AssetModelSpec(
           assetKey: 'assets/models/ggml-base.bin',
           fileName: 'ggml-base.bin',
           // Optional: paste SHA-256 & byte size printed by scripts/fetch_models.sh.
         ),
         llm: AssetModelSpec(
           assetKey: 'assets/models/qwen3-0.6b-q4_k_m.gguf',
           fileName: 'qwen3-0.6b-q4_k_m.gguf',
         ),
         vad: AssetModelSpec(
           assetKey: 'assets/models/ggml-silero-v5.1.2.bin',
           fileName: 'ggml-silero-v5.1.2.bin',
         ),
         // Optional domain LoRA adapter bundled inside assets/models/:
         // loraAdapter: AssetModelSpec(
         //   assetKey: 'assets/models/domain-adapter.gguf',
         //   fileName: 'domain-adapter.gguf',
         // ),
       ),
       targetDirectoryProvider: getApplicationSupportDirectory,
       onProgress: onProgress,
     );
   }
   ```

   *(For desktop tests referencing local files directly, `FileSystemModelProvider` remains available.)*

### Step B — Embed Stock Native Runtimes (Android & iOS)

Run the build script once per target platform before `flutter build apk` / `flutter build ipa`:

```bash
# Android (arm64-v8a, NDK r28+, 16 KB ELF aligned):
# Copies .so files into gitignored packages/voice_assistant_native/android/src/main/jniLibs/arm64-v8a/
ANDROID_NDK_HOME=/path/to/ndk/28.x ./scripts/build_native_libs.sh --platform android

# iOS (device + simulator xcframeworks):
# Copies llama.xcframework & whisper.xcframework into gitignored packages/voice_assistant_native/ios/Frameworks/
./scripts/build_native_libs.sh --platform ios

# macOS local development (Homebrew stock dylibs):
./scripts/build_native_libs.sh --platform macos
```

`voice_assistant_native` automatically packages any `.so` files in `android/src/main/jniLibs/arm64-v8a/` and any `.xcframework` in `ios/Frameworks/` during normal `flutter build` / `pod install` runs — zero extra build flags needed.

### Platform Permissions & iPad 4 GB Profile

Add permissions to `android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.RECORD_AUDIO" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
<uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS" />
```

Add microphone usage description to `ios/Runner/Info.plist`:

```xml
<key>NSMicrophoneUsageDescription</key>
<string>Microphone access is used for offline push-to-talk voice commands.</string>
```

For **4 GB RAM iPads** (Jetsam safety), use:

```dart
VoiceRuntimeConfig(
  maxContextTokens: 512,
  idleUnloadAfter: const Duration(seconds: 90),
  cpuThreads: 4,
  disableThinkingMode: true,
)
```

and keep `observeMemoryPressure: true` on `VoiceAssistantController`.

---

## 3. Configure Domain Contracts

Keep all domain schemas, catalogs, validators, and PII redactors strictly inside your host app.

### 3.1 `ActionRegistry` (Global + Per-Screen Actions)

Always bound array schemas with `maxItems` so GBNF prevents runaway array repetition on small on-device models:

```dart
import 'package:voice_assistant_core/voice_assistant_core.dart';

ActionRegistry buildActionRegistry() {
  final registry = InMemoryActionRegistry();

  registry.registerGlobalActions(const <ActionSchema>[
    ActionSchema(
      name: 'navigate',
      description: 'Open a screen in the app.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'target': <String, Object?>{
            'type': 'string',
            'enum': <String>['home', 'inventory', 'orders'],
          },
        },
        'required': <String>['target'],
      },
      // Tier-1 fast path (bypasses LLM completely).
      fastPathPatterns: <String>[
        r'^(?:open |go to )?(?<target>home|inventory|orders)$',
        'open inventory',
        'open orders',
      ],
    ),
    ActionSchema(
      name: 'reject_action',
      description: 'Use when the utterance is out of scope or unclear.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
    ),
  ]);

  registry.registerScreenActions('orders', const <ActionSchema>[
    ActionSchema(
      name: 'create_order',
      description: 'Create a supply order with one or more line items.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'items': <String, Object?>{
            'type': 'array',
            'minItems': 1,
            'maxItems': 6, // Prevents runaway repetition under GBNF.
            'items': <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'item_name': <String, Object?>{'type': 'string'},
                'quantity': <String, Object?>{'type': 'integer', 'minimum': 1},
              },
              'required': <String>['item_name', 'quantity'],
            },
          },
        },
        'required': <String>['items'],
      },
      entityFields: <String>['items[].item_name'],
    ),
  ]);

  return registry;
}
```

### 3.2 `FuzzyCatalogEntityResolver` & Live Catalog Refresh

```dart
import 'package:voice_assistant_core/voice_assistant_core.dart';

FuzzyCatalogEntityResolver buildEntityResolver(List<CatalogEntry> entries) {
  return FuzzyCatalogEntityResolver(
    entries: entries,
    // Add TurkishSuffixStemmer if users speak Turkish inflected nouns.
    normalizers: const <TextNormalizer>[TurkishSuffixStemmer()],
    highConfidenceThreshold: 0.8,
    topK: 3,
  );
}

// Refresh at runtime after syncing a new catalog snapshot (no restart needed):
// sdk.refreshCatalog(updatedEntries);
```

### 3.3 `ActionValidator` (Allow / Warn / Reject)

```dart
import 'package:voice_assistant_core/voice_assistant_core.dart';

ActionValidationResult validateAction({
  required String tool,
  required Map<String, Object?> args,
  required String rawTranscript,
  ScreenContext? context,
}) {
  if (tool == 'create_order') {
    final items = args['items'];
    if (items is List<Object?>) {
      final warnings = <String>[];
      for (final rawItem in items) {
        if (rawItem is Map<String, Object?>) {
          final qty = rawItem['quantity'];
          if (qty is int && qty > 50) {
            warnings.add('Large quantity ($qty) — please double-check.');
          }
        }
      }
      return ActionValidationResult.allow(warnings: warnings);
    }
    return const ActionValidationResult.reject(
      reason: VoiceRejectionReason.ambiguous,
      message: 'Missing order line items.',
    );
  }
  return const ActionValidationResult.allow();
}
```

### 3.4 Idempotent `PiiRedactor`

`PiiRedactor.redact()` may run in both `VoiceAssistantSdk.recordConfirmedDelta()` and `SqlCipherTelemetryStore.recordDelta()`, so keep it idempotent:

```dart
import 'package:voice_assistant_core/voice_assistant_core.dart';

class AppPiiRedactor implements PiiRedactor {
  const AppPiiRedactor({this.sensitiveNames = const <String>[]});

  final List<String> sensitiveNames;

  static final RegExp _email = RegExp(r'\b[\w.+-]+@[\w-]+\.[\w.-]+\b');
  static final RegExp _phone = RegExp(r'\+?\d[\d\s\-()]{7,}\d');
  static final RegExp _refCode = RegExp(r'\b[A-Z0-9]{6,8}\b');

  @override
  String redact(String transcript) {
    var result = transcript
        .replaceAll(_email, '[EMAIL]')
        .replaceAll(_phone, '[PHONE]')
        .replaceAll(_refCode, '[CODE]');
    for (final name in sensitiveNames) {
      if (name.trim().isNotEmpty) {
        result = result.replaceAll(
          RegExp(RegExp.escape(name.trim()), caseSensitive: false),
          '[NAME]',
        );
      }
    }
    return result;
  }
}
```

---

## 4. Live Microphone Capture (`AudioInputBackend` + `PlatformAudioInputAdapter`)

Wrap your platform recorder (e.g., `record` streaming 16 kHz mono PCM16, or custom Android `AudioRecord` / iOS `AVAudioEngine` channels) in `AudioInputBackend`, and pass it into `PlatformAudioInputAdapter` to gain:

- 16 kHz mono 16-bit PCM enforcement
- Configurable max-duration haptic auto-stop (12–15 s default)
- `< 300 ms` accidental-tap discard
- Bluetooth headset > wired headset > built-in mic routing priority
- OS audio-focus interruption abort handling
- Peak-clipping protection

```dart
import 'dart:async';
import 'dart:typed_data';

import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

/// Template backend bridging a streaming 16 kHz mono PCM16 platform recorder
/// (e.g., package:record AudioRecorder.startStream or native channels).
class StreamingPcmAudioBackend implements AudioInputBackend {
  final BytesBuilder _pcmBytes = BytesBuilder(copy: false);
  final StreamController<List<AudioInputRoute>> _routeChanges =
      StreamController<List<AudioInputRoute>>.broadcast();
  final StreamController<AudioInterruptionEvent> _interruptions =
      StreamController<AudioInterruptionEvent>.broadcast();

  StreamSubscription<Uint8List>? _audioSub;

  @override
  Stream<List<AudioInputRoute>>? get routeChanges => _routeChanges.stream;

  @override
  Stream<AudioInterruptionEvent>? get interruptions => _interruptions.stream;

  @override
  Future<void> startRecording({
    required AudioCaptureConfig config,
    required AudioInputRoute route,
  }) async {
    _pcmBytes.clear();

    // Replace with your recorder plugin call, e.g.:
    // final stream = await _recorder.startStream(const RecordConfig(
    //   encoder: AudioEncoder.pcm16bits,
    //   sampleRate: 16000,
    //   numChannels: 1,
    //   autoGain: true,
    // ));
    // _audioSub = stream.listen(_pcmBytes.add);
    //
    // Note: forward OS audio-focus loss / disconnect events to:
    // _interruptions.add(const AudioInterruptionEvent(
    //   reason: AudioInterruptionReason.audioFocusLoss,
    // ));
  }

  @override
  Future<Int16List> stopRecording() async {
    await _audioSub?.cancel();
    _audioSub = null;
    // Also stop the underlying recorder here (e.g. await _recorder.stop()).

    final raw = _pcmBytes.takeBytes();
    final evenLength = raw.length & ~1;
    final view = ByteData.sublistView(raw, 0, evenLength);
    final samples = Int16List(evenLength ~/ 2);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = view.getInt16(i * 2, Endian.little);
    }
    return samples;
  }

  @override
  Future<void> abortRecording() async {
    await _audioSub?.cancel();
    _audioSub = null;
    _pcmBytes.clear();
    // Cancel/stop the underlying recorder and discard buffered audio.
  }

  @override
  Future<List<AudioInputRoute>> getAvailableRoutes() async {
    // Query connected Bluetooth / wired devices via platform audio session API.
    return const <AudioInputRoute>[AudioInputRoute.builtInMic];
  }

  @override
  Future<void> selectInputRoute(AudioInputRoute route) async {
    // Apply preferred input route via platform audio session API.
  }

  @override
  Future<void> dispose() async {
    await abortRecording();
    await _routeChanges.close();
    await _interruptions.close();
  }
}

PlatformAudioInputAdapter createAudioAdapter() {
  return PlatformAudioInputAdapter(
    backend: StreamingPcmAudioBackend(),
    config: AudioCaptureConfig(
      maxUtteranceDuration: const Duration(seconds: 15),
      minUtteranceDuration: const Duration(milliseconds: 300),
      enableAgc: true,
      enableClippingProtection: true,
    ),
  );
}
```

---

## 5. Encrypted Telemetry & Feedback Loop (`SqlCipherTelemetryStore`)

Zero raw audio is persisted. Only PII-redacted correction deltas are stored in SQLCipher-encrypted SQLite with a 7-day TTL and deleted immediately after upload.

```dart
import 'dart:math';

import 'package:voice_assistant_core/voice_assistant_core.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

/// Replace FlutterSecureStorage calls with your chosen Keystore/Keychain plugin.
class SecureKeyProvider implements TelemetryKeyProvider {
  static const String _storageKey = 'voice_telemetry_sqlcipher_key';
  String? _cached;

  @override
  Future<String> getOrCreateKey() async {
    final existing = _cached; // e.g., await _secureStorage.read(key: _storageKey)
    if (existing != null && existing.trim().isNotEmpty) {
      return existing;
    }
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    final generated = bytes
        .map((int b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    // Persist with Android Keystore / iOS Keychain:
    // await _secureStorage.write(key: _storageKey, value: generated);
    _cached = generated;
    return generated;
  }
}

/// Replace database calls with sqflite_sqlcipher (or another SQLCipher driver).
class SqlCipherDbAdapter implements EncryptedTelemetryDatabase {
  @override
  Future<void> open({
    required String databasePath,
    required String encryptionKey,
  }) async {
    // _db = await openDatabase(
    //   databasePath,
    //   password: encryptionKey,
    //   version: 1,
    // );
  }

  @override
  Future<void> execute(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]) async {
    // await _db.execute(sql, arguments);
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]) async {
    // final rows = await _db.rawQuery(sql, arguments);
    // return rows.map((r) => Map<String, Object?>.from(r)).toList();
    return const <Map<String, Object?>>[];
  }

  @override
  Future<void> close() async {
    // await _db.close();
  }
}

SqlCipherTelemetryStore buildTelemetryStore({
  required String databasePath,
  required PiiRedactor piiRedactor,
}) {
  return SqlCipherTelemetryStore(
    database: SqlCipherDbAdapter(),
    keyProvider: SecureKeyProvider(),
    databasePath: databasePath,
    piiRedactor: piiRedactor,
  );
}
```

### Recording & Syncing Correction Deltas

```dart
// On Glance-and-Tap confirm:
await sdk.recordConfirmedDelta(
  module: 'orders',
  rawTranscript: draft.rawTranscript,
  predictedAction: <String, Object?>{'tool': draft.tool, 'args': draft.args},
  actualAction: <String, Object?>{'tool': draft.tool, 'args': editedArgs},
  deltaType: wasEdited ? 'EDITED' : 'ACCEPTED',
);

// On user cancel:
await sdk.recordConfirmedDelta(
  module: 'orders',
  rawTranscript: draft.rawTranscript,
  predictedAction: <String, Object?>{'tool': draft.tool, 'args': draft.args},
  actualAction: const <String, Object?>{},
  deltaType: 'REJECTED',
);

// Periodic background upload job:
final pending = await telemetryStore.pendingDeltas();
if (pending.isNotEmpty) {
  final uploaded = await uploadToYourBackend(pending);
  if (uploaded) {
    await telemetryStore.markSynced(
      pending.map((CorrectionDelta d) => d.id).toList(),
    );
  }
}
```

---

## 6. Multi-Screen Context Switching

Update `sdk.setActiveContext(...)` whenever the active route changes so `SchemaGbnfCompiler` only allows tools relevant to the visible screen (and automatically cancels stale in-flight requests from the previous screen):

```dart
import 'package:flutter/widgets.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

class VoiceRouteObserver extends NavigatorObserver {
  VoiceRouteObserver(this.sdk);

  final VoiceAssistantSdk sdk;

  void _syncRoute(Route<dynamic>? route) {
    final name = route?.settings.name;
    if (name == null || name.isEmpty) {
      return;
    }
    final screenId = switch (name) {
      '/' => 'home',
      '/inventory' => 'inventory',
      '/orders' => 'orders',
      _ => name.replaceFirst(RegExp(r'^/+'), ''),
    };
    sdk.setActiveContext(ScreenContext(screenId: screenId));
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _syncRoute(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _syncRoute(previousRoute);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _syncRoute(newRoute);
}
```

If using `GoRouter`, attach a listener to `router.routerDelegate` and call `sdk.setActiveContext(ScreenContext(screenId: mappedId))` when `currentConfiguration.uri.path` changes.

---

## 7. Complete UI & Human-in-the-Loop Wiring

Use `NativeEngineBundle.create(...)` so VAD, STT, and LLM share **one** background `Isolate` (lower startup time and RAM). Always dispose in order: `controller.dispose()` → `sdk.dispose()` → `bundle.dispose()`.

```dart
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

class HostVoiceShell extends StatefulWidget {
  const HostVoiceShell({required this.dbPath, super.key});

  final String dbPath;

  @override
  State<HostVoiceShell> createState() => _HostVoiceShellState();
}

class _HostVoiceShellState extends State<HostVoiceShell> {
  NativeEngineBundle? _bundle;
  VoiceAssistantController? _controller;
  SqlCipherTelemetryStore? _telemetryStore;
  VoiceActionDraft? _resolvedDraft;
  ModelProvisioningProgress? _provisioningProgress;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    final redactor = const AppPiiRedactor();
    final telemetryStore = buildTelemetryStore(
      databasePath: widget.dbPath,
      piiRedactor: redactor,
    );
    final bundle = await NativeEngineBundle.create(includeVad: true);
    if (!mounted) {
      await bundle.dispose();
      await telemetryStore.close();
      return;
    }

    final sdk = VoiceAssistantSdk(
      modelProvider: buildModelProvider(
        onProgress: (ModelProvisioningProgress progress) {
          if (mounted) {
            setState(() => _provisioningProgress = progress);
          }
        },
      ),
      actionRegistry: buildActionRegistry(),
      entityResolver: buildEntityResolver(const <CatalogEntry>[]),
      piiRedactor: redactor,
      telemetryStore: telemetryStore,
      audioInputAdapter: createAudioAdapter(),
      vadEngine: bundle.vadEngine,
      sttEngine: bundle.sttEngine,
      llmEngine: bundle.llmEngine,
      actionValidator: validateAction,
      config: VoiceRuntimeConfig(
        cpuThreads: 4,
        maxContextTokens: 1024,
        idleUnloadAfter: const Duration(minutes: 3),
        inferenceTimeout: const Duration(seconds: 8),
        disableThinkingMode: true,
        forcedLanguage: null, // or 'tr' / 'en'
        sttInitialPrompt: 'App commands: inventory, orders, coffee, water.',
        useGpu: true, // set false for CPU-only fallback
      ),
    );

    sdk.setActiveContext(const ScreenContext(screenId: 'orders'));

    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: false, // We dispose sdk before bundle in dispose().
      observeMemoryPressure: true,
      onError: (Object error, StackTrace _) {
        debugPrint('Voice PTT error: $error');
      },
    );

    _bundle = bundle;
    _telemetryStore = telemetryStore;
    await controller.initialize();
    if (!mounted) {
      controller.dispose();
      await sdk.dispose();
      await bundle.dispose();
      await telemetryStore.close();
      return;
    }
    setState(() {
      _provisioningProgress = null;
      _controller = controller;
    });
  }

  @override
  void dispose() {
    final controller = _controller;
    final bundle = _bundle;
    final store = _telemetryStore;
    controller?.dispose();
    if (controller != null && bundle != null) {
      unawaited(
        controller.sdk
            .dispose()
            .whenComplete(bundle.dispose)
            .whenComplete(() => store?.close()),
      );
    } else if (bundle != null) {
      unawaited(bundle.dispose().whenComplete(() => store?.close()));
    }
    super.dispose();
  }

  /// Merges a user-selected entity candidate back into partialArgs for top-level
  /// fields or simple array paths like `items[0].item_name`.
  Map<String, Object?> _applyCandidate(
    VoiceLowConfidence event,
    EntityCandidate candidate,
  ) {
    final copy = jsonDecode(jsonEncode(event.partialArgs)) as Map<String, Object?>;
    final segments = event.field.split('.');
    Object? cursor = copy;
    for (var i = 0; i < segments.length - 1; i++) {
      final seg = segments[i];
      final match = RegExp(r'^([^[]+)\[(\d+)\]$').firstMatch(seg);
      if (match != null && cursor is Map<String, Object?>) {
        final list = cursor[match.group(1)!];
        final idx = int.parse(match.group(2)!);
        if (list is List<Object?> && idx < list.length) {
          cursor = list[idx];
          continue;
        }
      }
      if (cursor is Map<String, Object?>) {
        cursor = cursor[seg];
      }
    }
    if (cursor is Map<String, Object?>) {
      cursor[segments.last] = candidate.id;
    }
    return copy;
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      final p = _provisioningProgress;
      return Scaffold(
        body: Center(
          child: p == null
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const CircularProgressIndicator(),
                    const SizedBox(height: 12),
                    Text(
                      'Preparing offline models '
                      '(${p.completedFiles + 1}/${p.totalFiles}): '
                      '${p.artifactName}',
                    ),
                  ],
                ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Voice Assistant')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: ListenableBuilder(
          listenable: controller,
          builder: (BuildContext context, _) {
            final draft = _resolvedDraft ??
                (controller.lastEvent is VoiceActionDraft
                    ? controller.lastEvent! as VoiceActionDraft
                    : null);

            if (draft != null) {
              return GlanceAndTapDraftSheet(
                draft: draft,
                // Optional custom editor for nested List/Map fields:
                fieldBuilder: (context, fieldKey, value, onChanged) {
                  if (value is List<Object?>) {
                    return Text('$fieldKey: ${value.length} item(s)');
                  }
                  return null; // Fall back to default editor.
                },
                onConfirm: (Map<String, Object?> editedArgs) {
                  final edited = jsonEncode(editedArgs) != jsonEncode(draft.args);
                  unawaited(
                    controller.sdk.recordConfirmedDelta(
                      module: 'orders',
                      rawTranscript: draft.rawTranscript,
                      predictedAction: <String, Object?>{
                        'tool': draft.tool,
                        'args': draft.args,
                      },
                      actualAction: <String, Object?>{
                        'tool': draft.tool,
                        'args': editedArgs,
                      },
                      deltaType: edited ? 'EDITED' : 'ACCEPTED',
                    ),
                  );
                  // Apply mutation in your host app state here.
                  setState(() => _resolvedDraft = null);
                  controller.clearLastEvent();
                },
                onCancel: () {
                  unawaited(
                    controller.sdk.recordConfirmedDelta(
                      module: 'orders',
                      rawTranscript: draft.rawTranscript,
                      predictedAction: <String, Object?>{
                        'tool': draft.tool,
                        'args': draft.args,
                      },
                      actualAction: const <String, Object?>{},
                      deltaType: 'REJECTED',
                    ),
                  );
                  setState(() => _resolvedDraft = null);
                  controller.clearLastEvent();
                },
              );
            }

            final event = controller.lastEvent;
            if (event is VoiceLowConfidence) {
              return LowConfidenceQuickPickChips.fromEvent(
                event: event,
                onSelected: (EntityCandidate candidate) {
                  setState(() {
                    _resolvedDraft = VoiceActionDraft(
                      tool: event.tool,
                      args: _applyCandidate(event, candidate),
                      rawTranscript: event.rawTranscript,
                      latency: Duration.zero,
                    );
                  });
                },
              );
            }

            if (event is VoiceRejected) {
              return VoiceRejectedRetryBar.fromEvent(
                event: event,
                // Clear the rejected state so the user can hold PTT again.
                onRetry: controller.clearLastEvent,
                onQuickEdit: () {
                  controller.clearLastEvent();
                  // Open manual entry screen/dialog.
                },
              );
            }

            return const Center(child: Text('Hold the mic button to speak.'));
          },
        ),
      ),
      floatingActionButton: PushToTalkButton(controller: controller),
    );
  }
}
```

### Optional Hardware PTT Buttons

Bind Android rugged-device side keys or Bluetooth headset PTT buttons with `PttHardwareTrigger` (`voice_assistant_flutter`):

```dart
final trigger = PttHardwareTrigger(
  controller: controller,
  source: EventChannelPttHardwareEventSource(),
)..attach();
```

Emit press/release maps onto the `voice_assistant_flutter/hardware_ptt` `EventChannel` from native Android/iOS code; OS key-repeat events are automatically debounced.

### Optional Hands-Free Voice Trigger (`"Hey [App]"`)

Enable opt-in wake-word listening alongside `PushToTalkButton` using `WakeWordTrigger` and the built-in `SttWakeWordEngine` (reuses your loaded `SttEngine` + optional `VadEngine` with zero extra model files), or plug in a dedicated low-power KWS implementation of `WakeWordEngine` (e.g., Sherpa-ONNX KWS / openWakeWord):

```dart
final wakeConfig = WakeWordConfig(
  wakePhrases: const <String>['hey myapp', 'merhaba myapp'],
  sensitivity: 0.75,
  cooldown: const Duration(seconds: 2),
  silenceStopTimeout: const Duration(milliseconds: 1200),
  maxCommandDuration: const Duration(seconds: 12),
);

final wakeEngine = SttWakeWordEngine(
  sttEngine: bundle.sttEngine,
  vadEngine: bundle.vadEngine,
  forcedLanguage: 'en', // or 'tr' / null for auto-detect
);

final wakeTrigger = WakeWordTrigger(
  controller: controller,
  engine: wakeEngine,
  config: wakeConfig,
  audioSource: myWakeWordAudioStreamSource, // continuous 16 kHz PCM stream
);

// Wire to a user toggle (off by default in noisy cabins to save battery):
// await wakeTrigger.start();
// await wakeTrigger.stop();
```

- **One-shot:** Saying `"Hey MyApp, add two coffees"` extracts the trailing command and dispatches immediately via `sdk.processTranscript(...)`.
- **Two-step:** Saying `"Hey MyApp"` pauses briefly, captures the follow-up command until `silenceStopTimeout` (or `maxCommandDuration`), and dispatches via `sdk.feedPcm(...)`.
- **PTT priority & HITL safety:** Pressing manual PTT automatically pauses wake-word scanning and resumes afterward. Wake-word commands still emit `VoiceActionDraft`, `VoiceLowConfidence`, or `VoiceRejected` — never auto-committing mutations.

### Wireless Bluetooth Headphones (AirPods, Galaxy Buds, BLE Audio, Jabra)

Both `PlatformAudioInputAdapter` (PTT) and `WakeWordTrigger` (when using `RoutableWakeWordAudioStreamSource`) prioritize wireless headphones automatically:

1. `AudioInputRoute.bluetoothLeHeadset` (BLE Audio / LC3)
2. `AudioInputRoute.bluetoothHeadset` (Classic HFP / SCO earbuds & headsets)
3. `AudioInputRoute.wiredHeadset` (3.5 mm / USB-C)
4. `AudioInputRoute.builtInMic` (automatic fallback on disconnect)

`VoiceAssistantSdk.feedPcm(...)` and `SttWakeWordEngine.processFrame(...)` automatically resample non-16 kHz Bluetooth audio (`8 kHz` HFP CVSD, `24 kHz` AirPods wideband, `44.1 kHz`, `48 kHz` BLE Audio) to `16 kHz` mono PCM via `PcmResampler` — no extra conversion needed in your app.

#### Android Audio Session (Kotlin)

- Request `BLUETOOTH_CONNECT` at runtime on Android 12+ (API 31+) alongside `RECORD_AUDIO`.
- Configure `audioManager.mode = AudioManager.MODE_IN_COMMUNICATION`.
- **API 31+:** Call `audioManager.setCommunicationDevice(device)` preferring `TYPE_BLE_HEADSET`, then `TYPE_BLUETOOTH_SCO`, then `TYPE_WIRED_HEADSET`.
- **API 26–30:** Fall back to `audioManager.startBluetoothSco()` / `stopBluetoothSco()`.
- Register `AudioDeviceCallback` to push route changes into `routeChanges`.
- Forward `KeyEvent.KEYCODE_HEADSETHOOK` / `KEYCODE_MEDIA_PLAY_PAUSE` to the `voice_assistant_flutter/hardware_ptt` `EventChannel` (`source: 'bluetooth_headset'`) for earbud button PTT.

#### iOS Audio Session (Swift)

```swift
let session = AVAudioSession.sharedInstance()
try session.setCategory(
  .playAndRecord,
  mode: .voiceChat,
  options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
)
if let btInput = session.availableInputs?.first(where: {
  $0.portType == .bluetoothLE || $0.portType == .bluetoothHFP
}) {
  try session.setPreferredInput(btInput)
}
try session.setActive(true)
```

Observe `AVAudioSession.routeChangeNotification` to push hot-swap updates into `routeChanges`, and bind `MPRemoteCommandCenter.shared().togglePlayPauseCommand` to trigger earbud button PTT.

> **Hardware warmup note:** Classic Bluetooth HFP/SCO headsets take ~150–300 ms to open the microphone link when switching from media playback to capture; keeping `MODE_IN_COMMUNICATION` / `.voiceChat` active while listening avoids clipping the first syllable.

---

## 8. OTA Updates, Rollback Watchdog & Kill-Switch

Use `OtaModelUpdater` (SHA-256 verification, `base_model_version` check, atomic POSIX `rename` — never `bsdiff` on quantized merged GGUF weights) alongside `RollbackWatchdog`:

```dart
final watchdog = RollbackWatchdog(
  maxEditRate: 0.15, // Auto-revert if rolling edit rate exceeds 15%.
  rollingWindowSize: 20,
  minSamplesBeforeRollback: 5,
  activeArtifactPath: '$modelsDir/domain-adapter.gguf',
  lastKnownGoodPath: '$modelsDir/domain-adapter.gguf.bak',
);

final updater = OtaModelUpdater(
  installDir: modelsDir,
  installedBaseModelVersion: 'qwen3-0.6b-q4_k_m-v1',
);

final result = await updater.applyUpdate(
  sourceFilePath: downloadedFilePath,
  manifest: const OtaUpdateManifest(
    version: '1.1.0',
    sha256: '<64-char-hex-sha256>',
    baseModelVersion: 'qwen3-0.6b-q4_k_m-v1',
    kind: OtaArtifactKind.loraAdapter,
    targetFileName: 'domain-adapter.gguf',
  ),
);

// Remote kill-switch (disables voice mutations gracefully):
sdk.setKillSwitch(remoteFlagEnabled);
```

Pass `rollbackWatchdog: watchdog` into `VoiceAssistantSdk(...)` so load failures and `recordConfirmedDelta()` edit rates trigger rollback automatically.

---

## 9. Accuracy & Production Readiness Checklist

- **Domain vocabulary hint:** Set `VoiceRuntimeConfig.sttInitialPrompt` with key terms, product names, and ID formats (e.g., seat/SKU/location codes). This dramatically improved Whisper Base accuracy in our live EN/TR integration tests.
- **Language pinning:** If your app knows the user's UI language, set `forcedLanguage: 'tr'` or `'en'` instead of `null` (auto-detect drops confidence on very short phrases).
- **Bound arrays with `maxItems`:** Prevent untuned small LLMs from repeating array elements indefinitely.
- **LoRA fine-tuning:** For nested multi-item schemas or domain-specific phrasing, generate synthetic data and fine-tune Qwen3 0.6B using [`ml/lora_pipeline/`](../ml/lora_pipeline) (keeping thinking mode disabled: `<think>\n\n</think>\n`).
- **On-device benchmarks (`T07`):** Before pilot rollout, validate STT/LLM latency, battery/thermal behavior, and 4 GB iPad memory headroom using [`benchmarks/hardware_poc/`](../benchmarks/hardware_poc) and [`PILOT_CHECKLIST.md`](PILOT_CHECKLIST.md).
