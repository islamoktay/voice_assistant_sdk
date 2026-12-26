# voice_assistant_sdk

Offline-first, Flutter-first embedded voice assistant SDK organized as a Dart 3.6 Pub Workspace monorepo.

## Packages

| Package | Description |
| --- | --- |
| [`packages/voice_assistant_core`](packages/voice_assistant_core) | Headless pure-Dart SDK: 3-stage pipeline orchestration, `SchemaGbnfCompiler` (with `maxItems`), `Tier1IntentRouter`, `TurkishSuffixStemmer`, `FuzzyCatalogEntityResolver`, `OtaModelUpdater`, `RollbackWatchdog`, and pluggable domain contracts. |
| [`packages/voice_assistant_flutter`](packages/voice_assistant_flutter) | Optional Flutter UI & platform companion kit: `VoiceAssistantController`, drag-safe `PushToTalkButton`, HITL widgets (`GlanceAndTapDraftSheet`, `LowConfidenceQuickPickChips`, `VoiceRejectedRetryBar`), `PlatformAudioInputAdapter`, `MethodChannelAudioInputBackend`, `PttHardwareTrigger`, `WakeWordTrigger`, `AssetBundleModelProvider`, `SqlCipherTelemetryStore`, and `PlatformTelemetryKeyProvider`. |
| [`packages/voice_assistant_sqlcipher`](packages/voice_assistant_sqlcipher) | Optional SQLCipher Flutter plugin implementing `EncryptedTelemetryDatabase` (`PlatformSqlCipherDatabase`) off the UI thread on Android and iOS. |
| [`packages/voice_assistant_native`](packages/voice_assistant_native) | Flutter FFI plugin wrapping stock `llama.cpp`, `whisper.cpp`, and Silero VAD inside a shared background `Isolate` (`NativeEngineBundle`). |

## Documentation

- [`docs/QUICKSTART.md`](docs/QUICKSTART.md) — Minimal copy-paste setup.
- [`docs/INTEGRATION_GUIDE.md`](docs/INTEGRATION_GUIDE.md) — End-to-end host-app guide (live microphone, SQLCipher telemetry, route-aware context switching, Android/iOS builds, OTA updates, and tuning).
- [`docs/PILOT_CHECKLIST.md`](docs/PILOT_CHECKLIST.md) — MDM, privacy, acoustic QA, and hardware sign-off checklist.
- [`examples/airline_crew_demo`](examples/airline_crew_demo) — Runnable reference integration app (with optional native E2E test).

## Getting Started

```bash
./scripts/verify_workspace.sh
```

## Architecture Summary

- **Zero-connectivity runtime:** Designed to run 100% locally via stock native C++ engines (`llama.cpp` + `sherpa_onnx` / `whisper.cpp`) over Dart FFI.
- **Domain-agnostic contracts:** Host apps register their own per-screen action schemas, entity resolvers/normalizers, PII redaction denylists, and UI confirmation flows.
- **Human-in-the-loop safety:** Emits draft action events (`VoiceActionDraft`), low-confidence candidates (`VoiceLowConfidence`), or rejections (`VoiceRejected`) — never commits state autonomously.

## Autonomous Workflow

This repo uses a self-contained, contextless task queue in [`TODO.md`](TODO.md) with agent instructions in [`AGENTS.md`](AGENTS.md). In any fresh session, simply say **"do next"** to implement, verify, log, commit, and push the next unchecked task.

## License

Apache License 2.0 — see [LICENSE](LICENSE).
