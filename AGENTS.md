# AGENTS.md

Instructions for AI coding agents working in `voice_assistant_sdk`.

## `"do next"` Execution Protocol

When the user says `"do next"`, `"next"`, or `"continue"` (with or without extra context):

1. Read `TODO.md` at the repository root.
2. Read `## Architectural Invariants` and `## Decisions & Benchmark Log` before making any edits.
3. Select the **first unchecked `- [ ]` task** in `## Task Queue`.
4. **Hardware Gate Check:** If that task is tagged `[HARDWARE GATE]` and physical device results are not present in the user's message or `## Decisions & Benchmark Log`, report the exact measurements/decisions needed and ask whether to pause for device data or skip to the next `[SOFTWARE]` task.
5. Implement **only that single task** cleanly and completely—do not start subsequent tasks in the same turn.
6. Run every command under that task's **Verify** section (plus workspace formatting, strict static analysis, and affected package tests). Fix all issues until every check exits `0`.
7. Mark the task `- [x]` in `TODO.md`, append a single-line summary (`date • commit • notes`) to `## Completed Log` (and update `## Decisions & Benchmark Log` if the task locks a decision), then commit and push to `origin/main` using the task's **Commit** message.

## Workspace Commands

Always run `flutter pub get` (not `dart pub get`) at the repository root because `packages/voice_assistant_flutter` depends on the Flutter SDK.

```bash
flutter pub get
dart format --output=none --set-exit-if-changed packages/
dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter
(cd packages/voice_assistant_core && dart test)
(cd packages/voice_assistant_flutter && flutter test)
```

## Non-Negotiable Conventions

- **Strict Dart typing:** `strict-casts: true`, `strict-inference: true`, `strict-raw-types: true` (always specify explicit generic type arguments such as `Map<String, Object?>`, `List<ActionSchema>`).
- **Package boundary rules:**
  - `packages/voice_assistant_core`: Zero Flutter UI, zero BLoC/Riverpod, zero airline domain logic.
  - `packages/voice_assistant_flutter`: Zero BLoC/Riverpod, zero airline domain logic.
  - All airline schemas, SKU catalogs, manifest PII redactors, and BLoC bindings belong strictly in `examples/airline_crew_demo/` or the consuming host app.
- **No model weights or native binaries in git:** Never commit `.gguf`, `.onnx`, `.bin`, `.so`, `.dylib`, or `.xcframework` artifacts.
- **Stock native runtimes:** Load models via filesystem paths (`ModelProvider`) so upstream `llama.cpp` and `whisper.cpp` / `sherpa_onnx` remain unmodified.
