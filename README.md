# voice_assistant_sdk

Offline-first, Flutter-first embedded voice assistant SDK organized as a Dart 3.6 Pub Workspace monorepo.

## Packages

| Package | Description |
| --- | --- |
| [`packages/voice_assistant_core`](packages/voice_assistant_core) | Headless pure-Dart SDK: lifecycle orchestration, pluggable domain contracts (`ActionRegistry`, `ModelProvider`, `EntityResolver`, `PiiRedactor`, `AudioInputAdapter`, `TelemetryStore`), typed `Stream<VoiceEvent>`, and upcoming native FFI bindings. |
| [`packages/voice_assistant_flutter`](packages/voice_assistant_flutter) | Optional Flutter UI & platform companion kit: `VoiceAssistantController` (`ChangeNotifier`), accessible `PushToTalkButton`, and upcoming Glance-and-Tap confirmation & hardware PTT adapters. |

## Getting Started

```bash
flutter pub get
dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter
(cd packages/voice_assistant_core && dart test)
(cd packages/voice_assistant_flutter && flutter test)
```

## Architecture Summary

- **Zero-connectivity runtime:** Designed to run 100% locally via stock native C++ engines (`llama.cpp` + `sherpa_onnx` / `whisper.cpp`) over Dart FFI.
- **Domain-agnostic contracts:** Host apps register their own per-screen action schemas, entity resolvers/normalizers, PII redaction denylists, and UI confirmation flows.
- **Human-in-the-loop safety:** Emits draft action events (`VoiceActionDraft`), low-confidence candidates (`VoiceLowConfidence`), or rejections (`VoiceRejected`) — never commits state autonomously.

## Autonomous Workflow

This repo uses a self-contained, contextless task queue in [`TODO.md`](TODO.md) with agent instructions in [`AGENTS.md`](AGENTS.md). In any fresh session, simply say **"do next"** to implement, verify, log, commit, and push the next unchecked task.

## License

Apache License 2.0 — see [LICENSE](LICENSE).
