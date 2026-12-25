# Quickstart — Integrating `voice_assistant_sdk`

Minimal copy-paste guide for wiring the offline-first voice assistant SDK into a Flutter host app using the core contracts (`ActionRegistry`, `ModelProvider`, `EntityResolver`, `PiiRedactor`) and `PushToTalkButton`.

For a complete runnable reference app (including airline schemas, Turkish suffix stemming, manifest PII redaction, and native engine profile toggling), see [`examples/airline_crew_demo`](../examples/airline_crew_demo).

## 1. Add Dependencies

Add the SDK packages to your host app's `pubspec.yaml`:

```yaml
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

## 3. Provide Local Model Paths (`ModelProvider`)

Use `FileSystemModelProvider` (MDM Option B) so stock native runtimes load weights directly from device storage without custom C++ loader forks or network downloads:

```dart
import 'package:voice_assistant_core/voice_assistant_core.dart';

ModelProvider buildModelProvider(String modelsDir) {
  return FileSystemModelProvider(
    paths: ModelBundlePaths(
      sttModelPath: '$modelsDir/ggml-base-q8_0.bin',
      llmModelPath: '$modelsDir/qwen3-0.6b-q4_k_m.gguf',
      vadModelPath: '$modelsDir/silero-vad.bin',
      // Optional dynamic LoRA adapter (must match base_model_version).
      // loraAdapterPath: '$modelsDir/domain-adapter.gguf',
    ),
  );
}
```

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
// Optional when running on-device inference:
// import 'package:voice_assistant_native/voice_assistant_native.dart';

class VoiceDemoPage extends StatefulWidget {
  const VoiceDemoPage({super.key});

  @override
  State<VoiceDemoPage> createState() => _VoiceDemoPageState();
}

class _VoiceDemoPageState extends State<VoiceDemoPage> {
  late final VoiceAssistantController _controller;

  @override
  void initState() {
    super.initState();

    final sdk = VoiceAssistantSdk(
      modelProvider: buildModelProvider('/path/to/models'),
      actionRegistry: buildActionRegistry(),
      entityResolver: buildEntityResolver(),
      piiRedactor: const AppPiiRedactor(),
      // Optional: wire native engines when model files are provisioned.
      // vadEngine: SileroVadEngine(),
      // sttEngine: SttNativeEngine(),
      // llmEngine: LlamaCppLlmEngine(),
      // Optional: attach PlatformAudioInputAdapter for 16 kHz PCM capture,
      // <300 ms bounce filter, max-duration haptic auto-stop, and headset priority.
      // audioInputAdapter: myAudioInputAdapter,
      config: VoiceRuntimeConfig(
        cpuThreads: 4,
        idleUnloadAfter: const Duration(minutes: 3),
        maxUtteranceDuration: const Duration(seconds: 15),
        minUtteranceDuration: const Duration(milliseconds: 300),
        inferenceTimeout: const Duration(seconds: 8),
        maxContextTokens: 1024,
        disableThinkingMode: true,
      ),
    );

    sdk.setActiveContext(const ScreenContext(screenId: 'inventory'));

    _controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      // Automatically forwards OS low-memory signals to sdk.handleMemoryPressure().
      observeMemoryPressure: true,
    );

    unawaited(_controller.initialize());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Voice Assistant')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            final event = _controller.lastEvent;
            return switch (event) {
              VoiceActionDraft() => GlanceAndTapDraftSheet(
                  draft: event,
                  onConfirm: (Map<String, Object?> editedArgs) {
                    // Commit mutation in your host app state here.
                  },
                  onCancel: () {
                    // Dismiss draft without committing.
                  },
                ),
              VoiceLowConfidence() => LowConfidenceQuickPickChips.fromEvent(
                  event: event,
                  onSelected: (EntityCandidate candidate) {
                    // Apply chosen candidate ID and proceed to confirmation.
                  },
                ),
              VoiceRejected() => VoiceRejectedRetryBar.fromEvent(
                  event: event,
                  onRetry: () => unawaited(_controller.startPtt()),
                  onQuickEdit: () {
                    // Open manual edit fallback UI.
                  },
                ),
              _ => const Center(child: Text('Hold the button to speak.')),
            };
          },
        ),
      ),
      floatingActionButton: PushToTalkButton(controller: _controller),
    );
  }
}
```

### Optional Hardware PTT Binding

To map physical side buttons (e.g., Samsung Galaxy Tab Active5 Active Key) or Bluetooth headset PTT presses to the same controller, bind `PttHardwareTrigger` (`packages/voice_assistant_flutter/lib/src/hardware/ptt_hardware_trigger.dart`), which debounces OS key-repeat events so `startPtt()` fires once per hold.

## 7. Verify Locally

Run the full workspace verification script (boundary checks, git binary check, `flutter pub get`, formatting, strict static analysis, Dart/Flutter tests, and Python benchmark/ML tests):

```bash
./scripts/verify_workspace.sh
```
