# Quickstart — Integrating `voice_assistant_sdk`

Minimal copy-paste guide for wiring the offline-first voice assistant SDK into a Flutter host app using the core contracts (`ActionRegistry`, `ModelProvider`, `EntityResolver`, `PiiRedactor`) and `PushToTalkButton`.

For the full production integration guide (live microphone `AudioInputBackend`, SQLCipher telemetry & delta sync, multi-screen route switching, Android/iOS native builds, OTA updates, and low-confidence merging), see [`INTEGRATION_GUIDE.md`](INTEGRATION_GUIDE.md). For a complete runnable reference app (including airline schemas, Turkish suffix stemming, manifest PII redaction, and native engine profile toggling), see [`examples/airline_crew_demo`](../examples/airline_crew_demo).

## 1. Add Dependencies

Add the SDK packages to your host app's `pubspec.yaml` using either a local `path:` dependency or a `git:` dependency:

```yaml
# Option A: local checkout (path)
dependencies:
  flutter:
    sdk: flutter
  voice_assistant_core:
    path: ../voice_assistant_sdk/packages/voice_assistant_core
  voice_assistant_flutter:
    path: ../voice_assistant_sdk/packages/voice_assistant_flutter
  # Optional: include when running stock llama.cpp / whisper.cpp / Silero VAD on-device.
  voice_assistant_native:
    path: ../voice_assistant_sdk/packages/voice_assistant_native

# Needed when your app lives outside the SDK's root Pub workspace.
dependency_overrides:
  voice_assistant_core:
    path: ../voice_assistant_sdk/packages/voice_assistant_core
```

```yaml
# Option B: git repository reference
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

# Override the workspace-resolved core constraint when consuming outside this repo.
dependency_overrides:
  voice_assistant_core:
    git:
      url: https://github.com/islamoktay/voice_assistant_sdk.git
      path: packages/voice_assistant_core
      ref: main
```

Run `flutter pub get` (not `dart pub get`).

## 2. Register Per-Screen Actions (`ActionRegistry`)

Register global actions available everywhere and screen-scoped actions compiled dynamically into compact GBNF grammars and Schema-in-Prompt (SIP) descriptions:

```dart
import 'package:voice_assistant_core/voice_assistant_core.dart';

ActionRegistry buildActionRegistry() {
  final registry = InMemoryActionRegistry();

  registry.registerGlobalActions(<ActionSchema>[
    const ActionSchema(
      name: 'navigate',
      description: 'Open a screen or record by target name.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'target': <String, Object?>{'type': 'string'},
        },
        'required': <String>['target'],
      },
      // Handled deterministically by Tier1IntentRouter (zero LLM call).
      fastPathPatterns: <String>[
        r'^open (?<target>[a-z0-9_ ]+)$',
      ],
    ),
  ]);

  registry.registerScreenActions('inventory', <ActionSchema>[
    const ActionSchema(
      name: 'add_item',
      description: 'Add a quantity of a catalog item.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'item_name': <String, Object?>{'type': 'string'},
          'quantity': <String, Object?>{'type': 'integer', 'minimum': 1},
        },
        'required': <String>['item_name', 'quantity'],
      },
      // Resolved against EntityResolver before emitting VoiceActionDraft.
      entityFields: <String>['item_name'],
    ),
  ]);

  return registry;
}
```

## 3. Bundle Models Inside the App (`AssetBundleModelProvider`)

For self-contained app distribution (zero MDM, zero runtime downloads), fetch the model files into your host app's gitignored `assets/models/` directory:

```bash
./scripts/fetch_models.sh --dir ../your_app/assets/models
```

Declare them under `flutter.assets` in `pubspec.yaml`, add `aaptOptions { noCompress += ["gguf", "bin", "onnx"] }` on Android, and wire `AssetBundleModelProvider` so models extract once on first launch:

```dart
import 'package:path_provider/path_provider.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

ModelProvider buildModelProvider() {
  return AssetBundleModelProvider(
    spec: const AssetModelBundleSpec(
      bundleVersion: 'v1.0.0',
      stt: AssetModelSpec(
        assetKey: 'assets/models/ggml-base.bin',
        fileName: 'ggml-base.bin',
      ),
      llm: AssetModelSpec(
        assetKey: 'assets/models/qwen3-0.6b-q4_k_m.gguf',
        fileName: 'qwen3-0.6b-q4_k_m.gguf',
      ),
      vad: AssetModelSpec(
        assetKey: 'assets/models/ggml-silero-v5.1.2.bin',
        fileName: 'ggml-silero-v5.1.2.bin',
      ),
    ),
    targetDirectoryProvider: getApplicationSupportDirectory,
  );
}
```

For local desktop testing against pre-downloaded files, use `FileSystemModelProvider`.

For safe over-the-air model refreshes, use `OtaModelUpdater` (SHA-256 verification, `base_model_version` check, atomic POSIX rename — never `bsdiff` on re-quantized merged GGUF weights) paired with `RollbackWatchdog` and `VoiceAssistantSdk.killSwitchEnabled`.

## 4. Configure Entity Resolution (`EntityResolver`)

Resolve natural-language item names (including Turkish inflected forms such as `"kahveler"` or `"su'dan"`) to canonical catalog IDs using `FuzzyCatalogEntityResolver` and `TurkishSuffixStemmer`:

```dart
import 'package:voice_assistant_core/voice_assistant_core.dart';

FuzzyCatalogEntityResolver buildEntityResolver() {
  return FuzzyCatalogEntityResolver(
    normalizers: const <TextNormalizer>[TurkishSuffixStemmer()],
    highConfidenceThreshold: 0.8,
    topK: 3,
    entries: const <CatalogEntry>[
      CatalogEntry(
        id: 'ITEM_WATER_500ML',
        displayLabel: 'Water 500 ml',
        aliases: <String>['water', 'su', 'küçük su'],
        field: 'item_name',
      ),
      CatalogEntry(
        id: 'ITEM_COFFEE',
        displayLabel: 'Filter Coffee',
        aliases: <String>['coffee', 'kahve'],
        field: 'item_name',
      ),
    ],
  );
}
```

To push updated catalogs at runtime without restarting the SDK (Fast Loop), call:

```dart
sdk.refreshCatalog(updatedEntries);
```

## 5. Redact PII Before Telemetry Storage (`PiiRedactor`)

Never persist raw audio or unredacted transcripts. Implement `PiiRedactor` for your domain (names, account IDs, confirmation codes, etc.):

```dart
import 'package:voice_assistant_core/voice_assistant_core.dart';

class AppPiiRedactor implements PiiRedactor {
  const AppPiiRedactor();

  static final RegExp _referenceCode = RegExp(r'\b[A-Z0-9]{6}\b');

  @override
  String redact(String transcript) {
    return transcript.replaceAll(_referenceCode, '[CODE]');
  }
}
```

Pass the redactor to `VoiceAssistantSdk` alongside `SqlCipherTelemetryStore` (from `voice_assistant_flutter`), which stores encrypted correction deltas using your Keystore/Keychain key provider, purges records older than 7 days, and deletes synced rows via `markSynced()`.

## 6. Wire `VoiceAssistantSdk`, `VoiceAssistantController` & `PushToTalkButton`

```dart
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

class VoiceDemoPage extends StatefulWidget {
  const VoiceDemoPage({super.key});

  @override
  State<VoiceDemoPage> createState() => _VoiceDemoPageState();
}

class _VoiceDemoPageState extends State<VoiceDemoPage> {
  VoiceAssistantController? _controller;
  NativeEngineBundle? _engineBundle;

  @override
  void initState() {
    super.initState();
    unawaited(_initVoiceAssistant());
  }

  Future<void> _initVoiceAssistant() async {
    // Share a single background NativeWorkerIsolate across VAD, STT, and LLM.
    final bundle = await NativeEngineBundle.create(
      includeVad: true,
    );
    if (!mounted) {
      await bundle.dispose();
      return;
    }

    final sdk = VoiceAssistantSdk(
      modelProvider: buildModelProvider(),
      actionRegistry: buildActionRegistry(),
      entityResolver: buildEntityResolver(),
      piiRedactor: const AppPiiRedactor(),
      vadEngine: bundle.vadEngine,
      sttEngine: bundle.sttEngine,
      llmEngine: bundle.llmEngine,
      // Optional: attach PlatformAudioInputAdapter backed by the built-in
      // Android/iOS MethodChannelAudioInputBackend (16 kHz PCM capture,
      // <300 ms bounce filter, max-duration haptic auto-stop, headset priority).
      // audioInputAdapter: PlatformAudioInputAdapter(
      //   backend: MethodChannelAudioInputBackend(),
      // ),
      // Optional: attach structured diagnostic logger (never breaks inference).
      // logger: VoiceLogBuffer(mirrorToStdout: kDebugMode).call,
      config: VoiceRuntimeConfig(
        cpuThreads: 4,
        idleUnloadAfter: const Duration(minutes: 3),
        maxUtteranceDuration: const Duration(seconds: 15),
        minUtteranceDuration: const Duration(milliseconds: 300),
        inferenceTimeout: const Duration(seconds: 8),
        maxContextTokens: 1024,
        maxOutputTokens: 128,
        disableThinkingMode: true,
        // Optional STT/runtime tuning knobs:
        forcedLanguage: 'tr', // or null for auto-detect
        sttInitialPrompt: 'App commands: inventory, coffee, water.',
        useGpu: true, // set false for CPU-only fallback
      ),
    );

    sdk.setActiveContext(const ScreenContext(screenId: 'inventory'));

    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: false,
      // Automatically forwards OS low-memory signals to sdk.handleMemoryPressure().
      observeMemoryPressure: true,
    );

    _engineBundle = bundle;
    setState(() {
      _controller = controller;
    });
    await controller.initialize();
  }

  @override
  void dispose() {
    final controller = _controller;
    final bundle = _engineBundle;
    controller?.dispose();
    if (controller != null && bundle != null) {
      unawaited(controller.sdk.dispose().whenComplete(bundle.dispose));
    } else if (bundle != null) {
      unawaited(bundle.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Voice Assistant')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final event = controller.lastEvent;
            return switch (event) {
              VoiceActionDraft() => GlanceAndTapDraftSheet(
                  draft: event,
                  onConfirm: (Map<String, Object?> editedArgs) {
                    // Commit mutation in your host app state here.
                    controller.clearLastEvent();
                  },
                  onCancel: controller.clearLastEvent,
                ),
              VoiceLowConfidence() => LowConfidenceQuickPickChips.fromEvent(
                  event: event,
                  onSelected: (EntityCandidate candidate) {
                    // Resumes any remaining entity fields + actionValidator.
                    unawaited(
                      controller.sdk.resolveLowConfidence(event, candidate),
                    );
                  },
                ),
              VoiceRejected() => VoiceRejectedRetryBar.fromEvent(
                  event: event,
                  // Clear the rejected event so the user can hold PTT again.
                  onRetry: controller.clearLastEvent,
                  onQuickEdit: () {
                    controller.clearLastEvent();
                    // Open manual edit fallback UI.
                  },
                ),
              _ => const Center(child: Text('Hold the button to speak.')),
            };
          },
        ),
      ),
      floatingActionButton: PushToTalkButton(controller: controller),
    );
  }
}
```

### Optional Hardware PTT & Hands-Free Wake-Word (`"Hey [App]"`)

- **Hardware PTT buttons:** Map physical side buttons (e.g., Samsung Galaxy Tab Active5 Active Key) or Bluetooth headset PTT presses using `PttHardwareTrigger` + `EventChannelPttHardwareEventSource`. On Android, forward key events via `VoiceAssistantFlutterPlugin.dispatchKeyEvent(event)`.
- **Hands-free wake-word trigger:** Wire `WakeWordTrigger` (`releaseMicOnPtt: true` default) + `MethodChannelWakeWordAudioSource` + `SttWakeWordEngine` (reuses your loaded `SttEngine` with zero extra models).
- **Encrypted telemetry out-of-the-box:** Add optional package `packages/voice_assistant_sqlcipher` and pair `PlatformSqlCipherDatabase()` + `PlatformTelemetryKeyProvider()` with `SqlCipherTelemetryStore`.
- **Localization & OTA hot-reload:** Pass `strings: const VoiceAssistantStrings.turkish()` to widgets, persist watchdog state with `FileRollbackStateStore`, layer OTA updates with `LayeredModelProvider`, verify signatures with `OtaModelUpdater.signatureVerifier`, and call `await sdk.reloadModels()` after a swap or revert.
- **Stage timings & test logs:** Read `draft.stageTimings` (`vad`, `stt`, `tier1`, `llm`, `entityResolution`, `validation`, `total`) and run tests with `VOICE_ASSISTANT_TEST_LOGS=1` for structured diagnostic output.

## 7. Verify Locally

Run the full workspace verification script (boundary checks, git binary check, `flutter pub get`, formatting, strict static analysis, Dart/Flutter tests, and Python benchmark/ML tests):

```bash
./scripts/verify_workspace.sh
```
