# TODO.md — Contextless Execution Plan

Self-contained task queue for `voice_assistant_sdk`. Any agent starting in a fresh session can execute this repository end-to-end by following the protocol below.

## Execution Protocol ("do next")

When prompted with `"do next"`, `"next"`, or `"continue"`:

1. Read `## Architectural Invariants` and `## Decisions & Benchmark Log` below.
2. Find the **first unchecked `- [ ]` task** in `## Task Queue`.
3. If the task is tagged `[HARDWARE GATE]` and physical device measurements have not been provided yet, explain what data is required and ask whether to wait or skip ahead to the next `[SOFTWARE]` task.
4. Implement **only that single task** following its exact **Files** and **Spec** requirements.
5. Run every command in its **Verify** section and fix any failures until all exit `0`.
6. Mark the task `- [x]` in this file, append a line (`YYYY-MM-DD • <short-sha> • <summary>`) to `## Completed Log`, and update `## Decisions & Benchmark Log` if applicable.
7. Commit all changes (including `TODO.md`) using the task's **Commit** message and push to `origin/main`.

## Architectural Invariants (Contextless Reference)

- **Reference Plan Doc:** [Offline Voice Assistant SDK — Architecture & Implementation Plan](https://docs.google.com/document/d/13L3kfTxRf243-NSJ1n__Jbft7KRV_yY2_YuK-0QwDFs/edit?tab=t.0)
- **Architecture (Path A — Flutter-First SDK):** Dart 3.6 Pub Workspace with headless `packages/voice_assistant_core` (pure Dart) and opt-in `packages/voice_assistant_flutter` (UI kit + platform adapters). Native C++ inference sits behind Dart FFI in `packages/voice_assistant_native` (added in T08).
- **Domain Separation:** Zero Flutter UI, zero BLoC/Riverpod, and zero airline domain logic inside `voice_assistant_core`. Zero BLoC/Riverpod and zero airline domain logic inside `voice_assistant_flutter`.
- **Zero-Connectivity Mandate:** 100% offline local inference at 35,000 ft. Zero cloud runtime calls and zero mandatory first-launch downloads.
- **Stock Native Runtimes Only:** Load models via filesystem paths (`ModelProvider`, Option B) so `llama.cpp` and `whisper.cpp` / `sherpa_onnx` remain stock with zero custom `AAsset_openFileDescriptor` forks.
- **Primary Model & Thinking Mode:** Qwen3 0.6B (`Q4_K_M`, Apache 2.0) in `llama.cpp`. **Always disable Qwen3 thinking mode** (`enable_thinking=false` / prefilled empty `<think>\n\n</think>`) in both runtime prompts and LoRA fine-tuning data so strict JSON GBNF logit masking never fights `<think>` tags.
- **Hardware Bottleneck & Budgets (Samsung Galaxy Tab Active5 / Exynos 1380):**
  - CPU: 4× Cortex-A78 @ 2.4 GHz + 4× Cortex-A55 @ 2.0 GHz — pin native inference to 3–4 performance cores.
  - Latency: `< 2.5 s` end-to-end (`STT <= 1.5 s`, `LLM <= 0.6 s`, `pre/post + dispatch <= 0.4 s`).
  - Footprint: `450–650 MB` flash, `> 2.5 GB` RAM safety buffer on 6 GB device, 60 fps UI budget, `< 5%` battery drain over 10–14 h (100–150 PTT cycles).
- **4 GB iPad Jetsam Fallback:** Tier 1 preserves unified `llama.cpp` with Qwen3 0.6B (`Q3_K_M` / `IQ4_XS`, ~300–350 MB), 512-token KV cap, and 90 s idle unload. FunctionGemma 270M + LiteRT-LM is strictly a Tier 2 last resort.
- **Human-in-the-Loop Safety:** Voice never commits mutations autonomously. Emit `VoiceActionDraft` (Glance-and-Tap confirm), `VoiceLowConfidence` (amber top-3 quick-pick), or `VoiceRejected` (raw transcript + retry/quick-edit).
- **Cabin Acoustics & PTT Guardrails:** Mandatory PTT in 75–85 dB(A) noise, 12–15 s max utterance haptic auto-stop, `< 300 ms` bounce filter, headset routing priority, OS audio-focus abort/retry, AGC clipping guard, `madvise(MADV_WILLNEED)` pre-warming on PTT press.
- **Packaging & Updates:** Android 15+ 16 KB ELF alignment (`-Wl,-z,max-page-size=16384`, NDK r28+, `useLegacyPackaging = false`, `sysconf(_SC_PAGESIZE)`, `zipalign -c -P 16 -v 4`). Do **not** use `bsdiff` on offline-merged re-quantized `Q4_K_M` GGUF files (use quarterly full-weight refreshes instead).
- **Privacy & Telemetry:** Zero raw audio persisted to disk. Correction deltas pass through `PiiRedactor` before writing to SQLCipher-encrypted SQLite (Keystore/Keychain key), delete immediately after upload, and expire on a 7-day TTL.

## Decisions & Benchmark Log

Update this table when `T07` (or explicit stakeholder sign-off) locks a choice.

| Decision | Current Default / Status | Locked Value | Notes |
| --- | --- | --- | --- |
| STT Runtime | TBD (`T07`) | — | Benchmark `whisper.cpp` (unified `ggml`) vs. `sherpa_onnx` (`int8`) |
| STT Model & Language | TBD (`T07`) | — | Whisper Base vs. Tiny `int8`; `task="transcribe"`; `tr` vs. auto-detect |
| LLM & Quantization | Default: Qwen3 0.6B `Q4_K_M` | — | Apache 2.0, thinking mode disabled |
| LoRA vs. Offline-Merged | TBD (`T07`) | — | Benchmark dynamic LoRA `r=16` vs. `r=8` vs. merged (`+150–200 ms` gate) |
| CPU Thread Count | Default: `4` (A78 cores) | — | Validate 3 vs. 4 pinned performance cores on Exynos 1380 |
| iPad 4 GB Profile | Default: Tier-1 `llama.cpp` | — | `Q3_K_M`/`IQ4_XS` + 512 KV cap + 90 s idle unload |
| MDM Delivery Mode | Default: Option B (filesystem) | — | Stock native runtimes, zero C++ loader forks |

## Completed Log

- `2026-12-25 • 448ec70 • T00: Initialized Dart 3.6 Pub Workspace (voice_assistant_core + voice_assistant_flutter), contracts, tests, and private GitHub repo.`
- `2026-12-25 • T01 • Added VadEngine, SttEngine, LlmEngine interfaces and Qwen3 PromptTemplateFormatter.`
- `2026-12-25 • T02 • Added CompiledScreenGrammar, SchemaGbnfCompiler (JSON Schema subset + SIP builder + regex-to-GBNF + reject_action fallback), and unit tests.`
- `2026-12-25 • T03 • Added Tier1RouteMatch, Tier1IntentRouter (case-insensitive normalized regex with named captures, Levenshtein literal fuzzy matcher, Turkish/English Unicode & apostrophe normalization), and unit tests.`
- `2026-12-25 • T04 • Added TurkishSuffixStemmer, CatalogEntry, FuzzyCatalogEntityResolver (pluggable normalizers, live updateCatalog, Levenshtein + token-prefix scoring, Turkish Unicode handling), and unit tests including 500-SKU <50ms check.`
- `2026-12-25 • T05 • Wired full 3-stage pipeline (VAD/STT, Tier-1 fast path, lazy Tier-2 LLM with GBNF & thinking disabled), strict JSON/schema validation, nested entity resolution, host validator, idle unload watchdog, memory pressure handler, audio interruption/auto-stop events, PII-redacted telemetry helper, and integration tests.`
- `2026-12-25 • T06 • Added 30-phrase TR/EN/code-switched benchmark corpus, stdlib Python latency/accuracy scoring harness with Turkish/English normalization, README, and unit tests.`
- `2026-12-25 • T11 • Added PlatformAudioInputAdapter (16 kHz mono PCM, max-duration haptic auto-stop, <300ms tap discard, BT>wired>built-in routing fallback, audio-focus interruption abort, AGC/clipping guard), wired WidgetsBindingObserver memory pressure forwarding in VoiceAssistantController, and added unit/widget tests.`
- `2026-12-25 • T12 • Added opt-in PttHardwareTrigger, PttHardwareEvent, PttHardwareEventSource, EventChannelPttHardwareEventSource (Android Active Key / Bluetooth headset PTT with repeat debouncing and cross-source hold protection), handleKeyEvent adapter, and unit tests.`
- `2026-12-25 • T13 • Added GlanceAndTapDraftSheet, LowConfidenceQuickPickChips, and VoiceRejectedRetryBar HITL widgets with accessibility semantics, exports, and widget tests.`
- `2026-12-25 • T14 • Added standalone examples/airline_crew_demo reference app with airline action registry, TurkishSuffixStemmer catering SKU resolver, seat/location + qty>20 validator, manifest PII redactor, HITL UI flow, and unit/widget/boundary tests.`
- `2026-12-25 • T15 • Added CorrectionDelta.id, TelemetryStore.markSynced, VoiceAssistantSdk.refreshCatalog fast-loop hook, SqlCipherTelemetryStore with injectable DB/key-provider adapters, 7-day TTL purge, chunked post-upload delete, mandatory PII redaction before write, and unit tests.`
- `2026-12-25 • T16 • Added pure-Dart streaming Sha256, OtaModelUpdater (SHA-256, base_model_version, bsdiff rejection, backup + atomic POSIX rename), RollbackWatchdog (load-failure & >15% Voice Edit Rate rollback, kill-switch), VoiceAssistantSdk integration, and unit tests.`
- `2026-12-25 • T08 • Added voice_assistant_native workspace package with stock llama.cpp dart:ffi bindings, background Isolate worker, cooperative C-heap abort flag, POSIX madvise(MADV_WILLNEED) pre-warming, sysconf(_SC_PAGESIZE) helper, NDK r28+ 16 KB Android/iOS build configs, unit tests, and opt-in desktop smoke test.`
- `2026-12-25 • T09 • Extended NativeWorkerIsolate for lazy multi-driver STT/VAD/LLM hosting with shared C-heap abort flag; added provisional pre-T07 stock whisper.cpp SttNativeEngine (task='transcribe' enforced) and SileroVadEngine with opt-in CabinNoiseSuppressor toggle, unit/mock tests, and opt-in smoke tests.`
- `2026-12-25 • T10 • Added ml/lora_pipeline with pure-stdlib TR/EN/CS synthetic ChatML dataset generator (thinking disabled, simulated STT noise), Unsloth/PEFT train_lora.py (--rank {8,16}, --merge), eval_gguf.py against corpus_v1.json, README, and unit tests.`
- `2026-12-25 • T14b • Wired voice_assistant_native (LlamaCppLlmEngine, SttNativeEngine, SileroVadEngine) behind VoiceEngineProfile toggle with FileSystemModelProvider, NativeModelConfig validation, graceful demo fallback banner, and unit/widget tests in airline_crew_demo.`
- `2026-12-25 • T17 • Added executable scripts/verify_workspace.sh, docs/QUICKSTART.md, and docs/PILOT_CHECKLIST.md; verified boundaries, formatting, strict analysis, Dart/Flutter tests, and Python checks.`

## Task Queue

- [x] **T01 `[SOFTWARE]` — Native Engine Interfaces & Qwen3 Prompt Formatter**
  - **Depends on:** `T00`
  - **Files:**
    - Create `packages/voice_assistant_core/lib/src/engines/vad_engine.dart`
    - Create `packages/voice_assistant_core/lib/src/engines/stt_engine.dart`
    - Create `packages/voice_assistant_core/lib/src/engines/llm_engine.dart`
    - Create `packages/voice_assistant_core/lib/src/engines/prompt_template_formatter.dart`
    - Export from `packages/voice_assistant_core/lib/voice_assistant_core.dart`
    - Create `packages/voice_assistant_core/test/src/engines/prompt_template_formatter_test.dart`
  - **Spec:**
    - Define `VadEngine` (`Future<void> load(String modelPath)`, `Future<Int16List> trimSilence(Int16List pcm, {int sampleRateHz = 16000})`, `Future<void> dispose()`).
    - Define `SttTranscription` (`text`, `language`, `averageConfidence`, `duration`) and `SttEngine` (`load`, `transcribe(Int16List pcm, {int sampleRateHz = 16000, String? forcedLanguage})`, `dispose`). Enforce transcription semantics only (never translation).
    - Define `LlmGenerationRequest` (`prompt`, `grammarGbnf`, `maxTokens`, `temperature`), `LlmGenerationResult` (`text`, `duration`, `tokensGenerated`), and `LlmEngine` (`bool get isLoaded`, `Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config)`, `Future<void> preWarm()`, `Future<LlmGenerationResult> generate(LlmGenerationRequest request)`, `Future<void> unload()`, `Future<void> dispose()`).
    - Implement `PromptTemplateFormatter` producing compact Qwen3 ChatML prompts injecting Schema-in-Prompt (SIP) system text and user transcript. When `disableThinkingMode == true`, prefill the assistant turn with `<think>\n\n</think>\n` so JSON GBNF decoding never fights thinking tokens.
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_core && dart test)`
  - **Commit:** `feat(core): add native engine interfaces and Qwen3 prompt formatter`

- [x] **T02 `[SOFTWARE]` — Dynamic `SchemaGbnfCompiler` & Schema-in-Prompt Builder**
  - **Depends on:** `T01`
  - **Files:**
    - Create `packages/voice_assistant_core/lib/src/grammar/schema_gbnf_compiler.dart`
    - Export from `packages/voice_assistant_core/lib/voice_assistant_core.dart`
    - Create `packages/voice_assistant_core/test/src/grammar/schema_gbnf_compiler_test.dart`
  - **Spec:**
    - Implement `CompiledScreenGrammar` (`screenId`, `gbnf`, `systemPromptSchema`, `allowedToolNames`).
    - Implement `SchemaGbnfCompiler.compile(String screenId, List<ActionSchema> actions)` supporting JSON Schema subset: `object` (`properties`, `required`), `array` (`items`, `minItems`), `string` (`enum`, `pattern` for e.g. seat/location codes, otherwise `safe-str`), `integer` (`minimum: 1` -> `pos-int ::= [1-9][0-9]*`, otherwise `int`), `boolean`.
    - Emit compact, whitespace-free JSON rules (cuts ~10–15% CPU decode tokens) with dashed-lowercase rule names.
    - Exclude unescaped control characters (`safe-str ::= [^"\\\x00-\x1F]+`) while preserving UTF-8 Turkish diacritics (`ğ, ş, ı, İ, ö, ü, ç`).
    - Always inject `reject_action` fallback into the root rule if not already present so out-of-domain queries resolve safely.
    - Fail fast on unsupported JSON Schema keywords (`oneOf`, `anyOf`, `$ref`, and unbounded recursive schemas) with descriptive errors.
    - Include unit tests covering single-action screens, optional fields, `enum`, `pattern`, `minimum: 1`, nested multi-seat `create_order` arrays, `reject_action` injection, unsupported keyword rejection, a Dart GBNF syntax self-check (all referenced rules defined, balanced quotes/brackets, no unescaped control characters), and a latency budget test verifying compilation completes well under budget (e.g., `< 50 ms`).
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_core && dart test)`
  - **Commit:** `feat(core): implement dynamic SchemaGbnfCompiler and SIP builder`

- [x] **T03 `[SOFTWARE]` — `Tier1IntentRouter` Fast Path**
  - **Depends on:** `T00`
  - **Files:**
    - Create `packages/voice_assistant_core/lib/src/routing/tier1_intent_router.dart`
    - Export from `packages/voice_assistant_core/lib/voice_assistant_core.dart`
    - Create `packages/voice_assistant_core/test/src/routing/tier1_intent_router_test.dart`
  - **Spec:**
    - Implement `Tier1RouteMatch` (`tool`, `args`, `score`, `matchedPattern`).
    - Implement `Tier1IntentRouter.match(String transcript, List<ActionSchema> actions)` evaluating `ActionSchema.fastPathPatterns` via case-insensitive normalized regex (capturing named groups into `args`) and a normalized Levenshtein fuzzy matcher for literal phrases (`>= 0.85` default threshold) with zero LLM invocation.
    - Normalize whitespace, punctuation, and lowercase safely for Turkish/English input (`İ`/`I` and diacritics handled cleanly).
    - Add unit tests covering exact regex capture (`"Go to seat 22F"`), Turkish navigation (`"Stok ekranını aç"`), minor typos via Levenshtein, Turkish Unicode edge cases (`İ`/`I`/`ı`/`i` case-folding, NFC vs. NFD combining diacritics, and apostrophe variants `'`, `’`), and non-matches returning `null` (falling through to Tier-2 LLM).
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_core && dart test)`
  - **Commit:** `feat(core): implement Tier1IntentRouter fast-path matcher`

- [x] **T04 `[SOFTWARE]` — Built-In `TurkishSuffixStemmer` & `FuzzyCatalogEntityResolver`**
  - **Depends on:** `T00`
  - **Files:**
    - Create `packages/voice_assistant_core/lib/src/normalizers/turkish_suffix_stemmer.dart`
    - Create `packages/voice_assistant_core/lib/src/normalizers/fuzzy_catalog_entity_resolver.dart`
    - Export from `packages/voice_assistant_core/lib/voice_assistant_core.dart`
    - Create `packages/voice_assistant_core/test/src/normalizers/normalizers_test.dart`
  - **Spec:**
    - Implement `TurkishSuffixStemmer implements TextNormalizer` stripping apostrophe-delimited and common Turkish inflectional suffixes (`'ya`, `'ye`, `'a`, `'e`, `'da`, `'de`, `'ta`, `'te`, `'dan`, `'den`, `'tan`, `'ten`, `'ı`, `'i`, `'u`, `'ü`, `-ler`, `-lar`, `-ya`, `-ye`, `-dan`, `-den`, `-da`, `-de`) without over-stemming short tokens (minimum stem length guard, e.g., preserve alphanumeric seat codes like `14A` from `"14A'ya"` -> `"14A"` and `"kahveler"` -> `"kahve"`).
    - Implement `CatalogEntry` (`id`, `displayLabel`, `aliases`, `field`) and `FuzzyCatalogEntityResolver implements EntityResolver` supporting pluggable `List<TextNormalizer>`, mutable `updateCatalog(List<CatalogEntry> entries)` (for Fast Loop refresh), Levenshtein + token-prefix scoring, and returning ordered top-`k` (`default: 3`) `EntityCandidate` items with `highConfidenceThreshold` (default `0.8`).
    - Add thorough unit tests for Turkish/English synonyms, suffix stripping, seat codes, Turkish Unicode edge cases (`İ`/`I`/`ı`/`i` case-folding, NFC vs. NFD combining diacritics, and apostrophe variants `'`, `’`), high-confidence match, low-confidence top-3 candidates, live catalog updates, and a Dart-side latency budget test for `FuzzyCatalogEntityResolver` against a ~500-SKU catalog (`< 50 ms`).
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_core && dart test)`
  - **Commit:** `feat(core): add TurkishSuffixStemmer and FuzzyCatalogEntityResolver`

- [x] **T05 `[SOFTWARE]` — End-to-End Pipeline Orchestration & Idle Unload Watchdog**
  - **Depends on:** `T01`, `T02`, `T03`, `T04`
  - **Files:**
    - Update `packages/voice_assistant_core/lib/src/contracts/action_registry.dart`
    - Update `packages/voice_assistant_core/lib/src/events/voice_event.dart`
    - Update `packages/voice_assistant_core/lib/src/contracts/audio_input_adapter.dart`
    - Update `packages/voice_assistant_core/lib/src/config/voice_runtime_config.dart`
    - Update `packages/voice_assistant_core/lib/src/voice_assistant_sdk.dart`
    - Update `packages/voice_assistant_core/test/voice_assistant_core_test.dart`
  - **Spec:**
    - Extend core contracts cleanly while preserving backwards compatibility:
      - `ActionSchema`: add optional `entityFields` metadata (default `const <String>[]`, supporting dotted/array paths like `items[].item_name`).
      - `VoiceActionDraft`: add optional `List<String> warnings = const <String>[]`.
      - `AudioInputAdapter`: add `abortCapture()` plus an interruption/auto-stop callback or event hook so `VoiceAssistantSdk` handles `VoiceRejectionReason.audioInterrupted` and max-duration auto-stop cleanly.
      - `VoiceRuntimeConfig`: add `inferenceTimeout` (default `const Duration(seconds: 8)`) and assertions enforcing `minUtteranceDuration < maxUtteranceDuration`, `idleUnloadAfter > Duration.zero`, and `inferenceTimeout > Duration.zero`.
    - Inject optional `VadEngine?`, `SttEngine?`, `LlmEngine?`, `SchemaGbnfCompiler`, `PromptTemplateFormatter`, `Tier1IntentRouter`, and a host validator callback (returning allow, allow with `warnings` attached to `VoiceActionDraft`, or reject with `VoiceRejected`) into `VoiceAssistantSdk` while keeping existing constructor calls backwards-compatible.
    - Add pre-load model file existence / non-zero size validation in `initialize()` (injectable/skippable for fake-engine tests).
    - Wire `feedPcm`: enforce `minUtteranceDuration` -> optional `vadEngine.trimSilence` -> `sttEngine.transcribe` -> empty check (`VoiceRejected`) -> fall back to global actions when `_activeContext == null` -> `tier1IntentRouter.match` (fast path emits `VoiceActionDraft`) -> otherwise lazy-load `llmEngine` if unloaded, build prompt + screen GBNF, call `llmEngine.generate`, strict `jsonDecode` + schema/tool check, route `reject_action` to `VoiceRejected`, resolve configured `entityFields` (including nested arrays) via `entityResolver` (emitting `VoiceLowConfidence` when `!result.isHighConfidence`), run host validator, else emit `VoiceActionDraft` (with any `warnings` and total measured latency).
    - Concurrency & cancellation guards: guard `startPtt()` while `state == processing`, track an utterance/request ID so `setActiveContext()` mid-inference drops stale results, handle `dispose()` safely mid-inference, and enforce `config.inferenceTimeout` so the SDK cannot stick in `processing`.
    - Wire `startPtt()` to call `llmEngine?.preWarm()` (if loaded) and reset the idle unload timer; implement configurable `Timer` invoking `llmEngine?.unload()` after `config.idleUnloadAfter`.
    - Add `handleMemoryPressure()` on `VoiceAssistantSdk` to immediately invoke `llmEngine?.unload()` when idle (4 GB iPad Jetsam protection).
    - Add `recordConfirmedDelta(...)` helper passing transcript through `piiRedactor.redact(...)` before writing to `telemetryStore.recordDelta(...)`.
    - Add integration and edge-case tests with fake engines covering: Tier-1 bypass (0 LLM calls), Tier-2 LLM draft with thinking disabled & GBNF passed, `reject_action` emission, low-confidence entity resolution (including nested array `entityFields`), host validator allow/warn/reject semantics, `_activeContext == null` global fallback, idle LLM unload timer firing, `handleMemoryPressure()`, all-silence PCM (VAD returns empty `Int16List`), `stopPtt()` before `startPtt()`, `startPtt()` while `processing`, screen change mid-inference dropping stale results, `dispose()` mid-inference, inference timeout, malformed/truncated LLM JSON, unknown tool name, missing required fields, wrong JSON value types, `<think>` tag leakage, and adversarial Turkish PII redaction (`"Ahmet Yılmaz'a"`, PNR) before telemetry write.
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_core && dart test)`
    - `(cd packages/voice_assistant_flutter && flutter test)`
  - **Commit:** `feat(core): wire full 3-stage pipeline, idle unload, and telemetry hooks`

- [x] **T06 `[SOFTWARE]` — Phase 1 Benchmark Corpus & Scoring Harness**
  - **Depends on:** `T00`
  - **Files:**
    - Create `benchmarks/hardware_poc/README.md`
    - Create `benchmarks/hardware_poc/corpus_v1.json`
    - Create `benchmarks/hardware_poc/score_results.py`
    - Create `benchmarks/hardware_poc/test_score_results.py`
  - **Spec:**
    - Author `corpus_v1.json` with 30 representative utterances: 10 pure Turkish, 10 pure English, and 10 code-switched (including short 1–2 s clips, seat codes like `14A`/`22F`/`18C`, cabin locations `GALLEY_FWD`/`LAV_2L`, multi-seat orders, and out-of-domain phrases expecting `reject_action`).
    - Implement `score_results.py` (standard library Python 3 only) reading a benchmark JSONL output file (`stt_ms`, `llm_ms`, `total_ms`, `expected_tool`, `predicted_tool`, `expected_args`, `predicted_args`, `peak_ram_mb`), computing p50/p95 latency, pass/fail against budgets (`STT <= 1500 ms`, `LLM <= 600 ms`, `E2E < 2500 ms`), tool/slot accuracy, and printing a Markdown report table.
    - Include unit tests in `test_score_results.py` with synthetic JSONL input.
  - **Verify:**
    - `python3 -m unittest benchmarks/hardware_poc/test_score_results.py`
    - `python3 -c "import json; d=json.load(open('benchmarks/hardware_poc/corpus_v1.json')); assert len(d)==30"`
  - **Commit:** `feat(benchmarks): add 30-phrase TR/EN corpus and latency scoring harness`

- [ ] **T07 `[HARDWARE GATE]` — Physical Device Benchmarking (Exynos 1380 & 4 GB iPad)**
  - **Depends on:** `T06`
  - **Files:**
    - Update `TODO.md` (`## Decisions & Benchmark Log`)
    - Create `benchmarks/hardware_poc/results_summary.md`
  - **Spec:**
    - Requires real device measurements on Samsung Galaxy Tab Active5 (Exynos 1380) and a 4 GB iPad:
      1. Whisper Base `int8` vs. Whisper Tiny `int8` across `whisper.cpp` (`ggml`) vs. `sherpa_onnx` (`task="transcribe"`, fixed `tr` vs. auto-detect, `<= 1.5 s` gate). Evaluate Zipformer Transducer only if Whisper misses budget.
      2. Qwen3 0.6B (`Q4_K_M`, thinking disabled) in stock `llama.cpp` with 3 vs. 4 pinned Cortex-A78 threads (`<= 0.6 s` gate).
      3. Dynamic GGUF LoRA overhead (`r=16` vs. `r=8`) vs. offline-merged `Q4_K_M` (`+150–200 ms` threshold).
      4. 2-hour rugged-case thermal & battery drain test (~100 PTT cycles, `< 5%` incremental drain).
      5. 4 GB iPad Jetsam test on Tier-1 Qwen3 0.6B (`Q3_K_M`/`IQ4_XS` + 512 KV cap + 90 s idle unload).
    - Record all measured numbers and locked runtime decisions in `## Decisions & Benchmark Log` and `results_summary.md`.
  - **Verify:**
    - All rows in `## Decisions & Benchmark Log` populated with measured justification.
  - **Commit:** `docs(benchmarks): record Phase 1 hardware results and locked runtime choices`

- [x] **T08 `[SOFTWARE]` — Native FFI Plugin & Stock `llama.cpp` Driver**
  - **Depends on:** `T05`, `T07`
  - **Files:**
    - Create `packages/voice_assistant_native/pubspec.yaml`
    - Create `packages/voice_assistant_native/analysis_options.yaml`
    - Create `packages/voice_assistant_native/lib/voice_assistant_native.dart`
    - Create `packages/voice_assistant_native/lib/src/llama_cpp_llm_engine.dart`
    - Create `packages/voice_assistant_native/lib/src/native_worker_isolate.dart`
    - Create Android/iOS build configs (NDK r28+, `-Wl,-z,max-page-size=16384`, `useLegacyPackaging = false`, `sysconf(_SC_PAGESIZE)`)
    - Update root `pubspec.yaml` workspace list
    - Create unit tests verifying FFI isolate protocol & graceful error handling when library/model is absent
  - **Spec:**
    - Wrap stock `llama.cpp` C API via `dart:ffi` on a dedicated background Dart Isolate so Flutter UI stays at 60 fps.
    - Support GBNF grammar sampler, `maxContextTokens` KV cache cap, `cpuThreads` performance-core hint, `unload()`, async `madvise(MADV_WILLNEED)` `preWarm()`, and cooperative inference timeout/abort handling inside `native_worker_isolate.dart`.
    - Add an opt-in desktop (macOS/Linux) native smoke test that loads `llama.cpp`, parses compiled GBNF grammars from `SchemaGbnfCompiler`, and verifies Turkish UTF-8 round-trips across the C FFI boundary.
    - Zero custom `AAsset_openFileDescriptor` C++ loader forks — consume filesystem paths from `ModelBundlePaths`.
  - **Verify:**
    - `flutter pub get`
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/`
    - `(cd packages/voice_assistant_core && dart test)`
    - `(cd packages/voice_assistant_flutter && flutter test)`
    - `(cd packages/voice_assistant_native && dart test)`
  - **Commit:** `feat(native): add voice_assistant_native FFI plugin and llama.cpp driver`

- [x] **T09 `[SOFTWARE]` — Stock STT + Silero VAD FFI Driver**
  - **Depends on:** `T08`, `T07`
  - **Files:**
    - Create `packages/voice_assistant_native/lib/src/stt_native_engine.dart`
    - Create `packages/voice_assistant_native/lib/src/silero_vad_engine.dart`
    - Export from `packages/voice_assistant_native/lib/voice_assistant_native.dart`
    - Add unit/mock-binding tests in `packages/voice_assistant_native/test/`
  - **Spec:**
    - Implement `SttEngine` using the STT runtime locked in `## Decisions & Benchmark Log` (`whisper.cpp` or `sherpa_onnx`). Enforce `task="transcribe"` (never translate) and thread pinning from `VoiceRuntimeConfig.cpuThreads`.
    - Implement `VadEngine` wrapping Silero VAD with optional front-end noise suppression toggle (for A/B cabin noise testing).
    - Run inference inside the existing background Isolate worker from `T08`, propagating cooperative inference timeout/abort handling.
    - Include an opt-in local native smoke test when model files are present.
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/`
    - `(cd packages/voice_assistant_core && dart test)`
    - `(cd packages/voice_assistant_flutter && flutter test)`
    - `(cd packages/voice_assistant_native && dart test)`
  - **Commit:** `feat(native): add stock STT and Silero VAD FFI drivers`

- [x] **T10 `[SOFTWARE]` — Bilingual Synthetic Data & LoRA Fine-Tuning Pipeline**
  - **Depends on:** `T07`
  - **Files:**
    - Create `ml/lora_pipeline/README.md`
    - Create `ml/lora_pipeline/generate_dataset.py`
    - Create `ml/lora_pipeline/train_lora.py`
    - Create `ml/lora_pipeline/eval_gguf.py`
    - Create `ml/lora_pipeline/test_generate_dataset.py`
  - **Spec:**
    - `generate_dataset.py`: generate 1,000+ JSONL training pairs (40% TR, 40% EN, 20% code-switched) with simulated STT noise (phonetic typos, dropped Turkish suffixes, filler words) and Qwen3 **thinking-disabled** chat formatting (`<think>\n\n</think>\n` before compact JSON).
    - `train_lora.py`: Unsloth/PEFT recipe for Qwen3 0.6B (`alpha=32`, `q_proj`/`v_proj`, configurable rank `r` from `T07`: `8` or `16`, plus optional offline-merge flag).
    - `eval_gguf.py`: validate strict JSON conformance, tool accuracy, and slot accuracy against `benchmarks/hardware_poc/corpus_v1.json`.
  - **Verify:**
    - `python3 -m unittest ml/lora_pipeline/test_generate_dataset.py`
    - `python3 -m py_compile ml/lora_pipeline/generate_dataset.py ml/lora_pipeline/train_lora.py ml/lora_pipeline/eval_gguf.py`
  - **Commit:** `feat(ml): add TR/EN synthetic dataset and LoRA fine-tuning pipeline`

- [x] **T11 `[SOFTWARE]` — Flutter Managed Audio Capture & Cabin Guardrails**
  - **Depends on:** `T00`
  - **Files:**
    - Create `packages/voice_assistant_flutter/lib/src/audio/platform_audio_input_adapter.dart`
    - Update `packages/voice_assistant_flutter/lib/src/voice_assistant_controller.dart`
    - Export from `packages/voice_assistant_flutter/lib/voice_assistant_flutter.dart`
    - Add unit tests in `packages/voice_assistant_flutter/test/platform_audio_input_adapter_test.dart`
  - **Spec:**
    - Implement `PlatformAudioInputAdapter implements AudioInputAdapter` (including `abortCapture()` and interruption/auto-stop callback/event hooks) with an injectable platform backend interface for testability.
    - Enforce 16 kHz mono 16-bit PCM capture, configurable `maxUtteranceDuration` (12–15 s) with haptic auto-stop callback, `< 300 ms` accidental-tap discard, deterministic Bluetooth/wired headset routing priority with graceful disconnect fallback, OS audio-focus interruption abort callback, and AGC peak-clipping protection configuration.
    - Wire `WidgetsBindingObserver.didHaveMemoryPressure` in `VoiceAssistantController` to call `sdk.handleMemoryPressure()`.
    - Add unit tests covering rapid double-tap PTT bounce, `stopPtt()` before `startPtt()` resolves, clipped/saturated PCM (`±32767`), OS audio-focus interruption mid-recording, haptic auto-stop, and memory pressure forwarding.
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_flutter && flutter test)`
  - **Commit:** `feat(flutter): add PlatformAudioInputAdapter with cabin audio guardrails`

- [x] **T12 `[SOFTWARE]` — Flutter Hardware Trigger Adapters**
  - **Depends on:** `T11`
  - **Files:**
    - Create `packages/voice_assistant_flutter/lib/src/hardware/ptt_hardware_trigger.dart`
    - Export from `packages/voice_assistant_flutter/lib/voice_assistant_flutter.dart`
    - Add unit tests in `packages/voice_assistant_flutter/test/ptt_hardware_trigger_test.dart`
  - **Spec:**
    - Provide opt-in `PttHardwareTrigger` abstraction binding Android physical Active Key (Samsung Galaxy Tab Active5) and Bluetooth headset PTT press/release events to `VoiceAssistantController.startPtt()` / `stopPtt()`.
    - Ensure repeated key-down events (OS key repeat) are debounced so `startPtt()` fires once per hold.
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_flutter && flutter test)`
  - **Commit:** `feat(flutter): add hardware Active Key and headset PTT trigger adapter`

- [x] **T13 `[SOFTWARE]` — Flutter Human-in-the-Loop UI Kit**
  - **Depends on:** `T00`
  - **Files:**
    - Create `packages/voice_assistant_flutter/lib/src/widgets/glance_and_tap_draft_sheet.dart`
    - Create `packages/voice_assistant_flutter/lib/src/widgets/low_confidence_quick_pick_chips.dart`
    - Create `packages/voice_assistant_flutter/lib/src/widgets/voice_rejected_retry_bar.dart`
    - Export all three from `packages/voice_assistant_flutter/lib/voice_assistant_flutter.dart`
    - Add widget tests in `packages/voice_assistant_flutter/test/hitl_widgets_test.dart`
  - **Spec:**
    - `GlanceAndTapDraftSheet`: displays predicted tool, editable key-value fields, optional warning highlights (e.g., high quantity), explicit **Confirm** and **Cancel** buttons (never auto-commits).
    - `LowConfidenceQuickPickChips`: amber-highlighted field with top-3 `EntityCandidate` chips invoking `onSelected(EntityCandidate)`.
    - `VoiceRejectedRetryBar`: shows raw transcript, one-tap **Retry** button, and **Quick Edit** fallback callback.
    - Include accessibility semantics and zero BLoC/Riverpod/airline coupling.
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_flutter && flutter test)`
  - **Commit:** `feat(flutter): add Glance-and-Tap, quick-pick, and retry UI widgets`

- [x] **T14 `[SOFTWARE]` — Airline Crew Reference App (`examples/airline_crew_demo`)**
  - **Depends on:** `T05`, `T13`
  - **Files:**
    - Create `examples/airline_crew_demo/` Flutter app referencing `voice_assistant_core` and `voice_assistant_flutter` via path dependencies
    - Create airline schema registry (`navigate`, `adjust_stock`, `create_order` multi-seat, `fill_form_field` with cabin locations `GALLEY_FWD`/`LAV_2L`/`DOOR_1R`, `reject_action`)
    - Create catering SKU resolver wired with `TurkishSuffixStemmer`, aircraft seat/location validator, quantity `> 20` warning flag, and manifest-aware `PiiRedactor`
    - Add widget/unit tests proving airline domain rules live 100% inside the example app
  - **Verify:**
    - `(cd examples/airline_crew_demo && flutter pub get && dart analyze --fatal-infos && flutter test)`
  - **Commit:** `feat(example): add airline_crew_demo reference SDK integration`

- [x] **T14b `[SOFTWARE]` — Wire Native Engines into Airline Crew Demo**
  - **Depends on:** `T08`, `T09`, `T14`
  - **Files:**
    - Update `examples/airline_crew_demo/pubspec.yaml`
    - Update `examples/airline_crew_demo/lib/` engine bootstrap/configuration
    - Update `examples/airline_crew_demo/test/`
  - **Spec:**
    - Add `voice_assistant_native` path dependency to `examples/airline_crew_demo` and wire `LlamaCppLlmEngine`, `SttNativeEngine`, and `SileroVadEngine` behind a runtime toggle/profile (fake engines vs. native on-device engines) using `FileSystemModelProvider`.
    - Add unit/widget tests verifying profile selection and graceful fallback message when local model paths are not provisioned.
  - **Verify:**
    - `(cd examples/airline_crew_demo && flutter pub get && dart analyze --fatal-infos && flutter test)`
  - **Commit:** `feat(example): wire native FFI engines into airline_crew_demo`

- [x] **T15 `[SOFTWARE]` — Encrypted Telemetry Store & Fast-Loop Catalog Refresh**
  - **Depends on:** `T04`, `T05`
  - **Files:**
    - Update `packages/voice_assistant_core/lib/src/contracts/telemetry_store.dart`
    - Create `packages/voice_assistant_flutter/lib/src/telemetry/sqlcipher_telemetry_store.dart` (injectable DB adapter interface + Keystore/Keychain key provider interface + 7-day TTL purge + post-upload delete)
    - Add `refreshCatalog(List<CatalogEntry> entries)` helper / hook documentation in `voice_assistant_core`
    - Add unit tests verifying TTL expiration, deletion after `markSynced()`, and mandatory PII redaction before write
  - **Spec:**
    - Add a unique `id` field on `CorrectionDelta` and `Future<void> markSynced(List<String> deltaIds)` on `TelemetryStore` (and `NoOpTelemetryStore`).
    - Implement `SqlCipherTelemetryStore` delegating storage/encryption to injectable DB and Keystore/Keychain key-provider interfaces, purging deltas older than 7 days, and deleting synced rows in `markSynced()`.
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_core && dart test) && (cd packages/voice_assistant_flutter && flutter test)`
  - **Commit:** `feat(telemetry): add encrypted delta store contract, TTL purge, and fast-loop hook`

- [x] **T16 `[SOFTWARE]` — Safe OTA Updater, Rollback Watchdog & Kill-Switch**
  - **Depends on:** `T05`
  - **Files:**
    - Create `packages/voice_assistant_core/lib/src/updates/ota_model_updater.dart`
    - Create `packages/voice_assistant_core/lib/src/updates/rollback_watchdog.dart`
    - Update `packages/voice_assistant_core/lib/src/voice_assistant_sdk.dart`
    - Export from `packages/voice_assistant_core/lib/voice_assistant_core.dart`
    - Create `packages/voice_assistant_core/test/src/updates/ota_updater_test.dart`
  - **Spec:**
    - `OtaModelUpdater`: verify SHA-256 checksum, enforce `base_model_version` compatibility tag, stage to temp file and atomically swap via POSIX `rename` (supports dynamic LoRA adapters or full-weight refreshes — never `bsdiff` on quantized merged GGUF).
    - `RollbackWatchdog`: automatically revert to last-known-good artifact on load failure or when rolling Voice Edit Rate exceeds `15%`, plus support a remote `killSwitchEnabled` flag disabling voice mutations gracefully.
    - Wire `RollbackWatchdog` and `killSwitchEnabled` into `VoiceAssistantSdk`: `startPtt()`/`feedPcm()` check the kill-switch and emit `VoiceRejected` when active, and `recordConfirmedDelta(...)` feeds the rolling Voice Edit Rate into `RollbackWatchdog`.
    - Unit tests using temp directories covering valid swap, bad checksum rejection, version mismatch rejection, load-failure rollback, `> 15%` Voice Edit Rate rollback, and kill-switch activation in `VoiceAssistantSdk`.
  - **Verify:**
    - `dart format --output=none --set-exit-if-changed packages/`
    - `dart analyze --fatal-infos packages/voice_assistant_core packages/voice_assistant_flutter`
    - `(cd packages/voice_assistant_core && dart test)`
  - **Commit:** `feat(core): add SHA-256 atomic OTA updater, rollback watchdog, and kill-switch`

- [x] **T17 `[SOFTWARE]` — Local Boundary Check, Quickstart & Demo Readiness**
  - **Depends on:** `T08`, `T09`, `T13`, `T14b`, `T15`, `T16`
  - **Files:**
    - Create `scripts/verify_workspace.sh`
    - Create `docs/QUICKSTART.md`
    - Create `docs/PILOT_CHECKLIST.md`
  - **Spec:**
    - `scripts/verify_workspace.sh`: lightweight local verification script checking package boundary rules (no Flutter/BLoC/airline domain in `packages/voice_assistant_core`, no BLoC/airline domain in `packages/voice_assistant_flutter`, and no `.gguf`/`.onnx`/`.bin`/`.so`/`.dylib`/`.xcframework` tracked in git), plus `flutter pub get`, `dart format --output=none --set-exit-if-changed packages/`, `dart analyze --fatal-infos`, Dart/Flutter tests, and Python benchmark/ML script tests.
    - `docs/QUICKSTART.md`: minimal copy-paste consumer integration guide covering `ActionRegistry`, `ModelProvider`, `EntityResolver`, `PiiRedactor`, and `PushToTalkButton`.
    - `docs/PILOT_CHECKLIST.md`: MDM Option B/A audit, InfoSec/Legal sign-off, 75–85 dB(A) A/B acoustic QA check, 4 GB iPad Jetsam sign-off, and post-v1 C++/Rust extraction trigger criteria.
  - **Verify:**
    - `bash -n scripts/verify_workspace.sh`
    - `./scripts/verify_workspace.sh`
  - **Commit:** `chore(docs): add local workspace verification script, quickstart, and pilot checklist`
