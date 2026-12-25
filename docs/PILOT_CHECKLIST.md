# Pilot Readiness Checklist

Pre-pilot gate checklist for deploying `voice_assistant_sdk` in offline operational environments (e.g., Samsung Galaxy Tab Active5 / Exynos 1380 and 4 GB iPad tablets).

> **Note:** Hardware gate task **`T07`** is still **pending physical device measurements**. Do not enter production pilot until `## Decisions & Benchmark Log` in [`TODO.md`](../TODO.md) is populated with measured device data and signed off.

---

## 1. Hardware Benchmark Gate (`T07`)

- [ ] **STT runtime & model locked:** `whisper.cpp` (`ggml`) vs. `sherpa_onnx` (`int8`); Base vs. Tiny; `task="transcribe"` enforced (never translate); `tr` vs. auto-detect; latency `<= 1.5 s`.
- [ ] **LLM thread pinning locked:** Qwen3 0.6B (`Q4_K_M`, thinking disabled) in stock `llama.cpp` tested with 3 vs. 4 pinned Cortex-A78 cores; latency `<= 0.6 s`.
- [ ] **End-to-end latency gate met:** `< 2.5 s` p95 (`STT <= 1.5 s`, `LLM <= 0.6 s`, `pre/post + dispatch <= 0.4 s`) on `benchmarks/hardware_poc/corpus_v1.json`.
- [ ] **LoRA vs. offline-merged decision locked:** Measured dynamic GGUF LoRA (`r=16` vs. `r=8`) overhead against the `+150–200 ms` threshold vs. offline-merged `Q4_K_M`.
- [ ] **Thermal & battery soak complete:** 2-hour rugged-case test (~100 PTT cycles) confirming `< 5%` incremental battery drain and no sustained thermal throttling.
- [ ] **`TODO.md` updated:** All `Locked Value` cells in `## Decisions & Benchmark Log` populated with measured justification and saved in `benchmarks/hardware_poc/results_summary.md`.

---

## 2. MDM Delivery Audit (Option B vs. Option A)

- [ ] **Option B (primary — filesystem paths) validated:** Verify MDM distributes model weights to a readable app-accessible directory resolved by `FileSystemModelProvider`, keeping stock upstream `llama.cpp` and `whisper.cpp` / `sherpa_onnx` runtimes unmodified (zero custom `AAsset_openFileDescriptor` C++ forks).
- [ ] **Option A contingency documented (if MDM cannot provision external files):** Record packaging fallback, APK/IPA size impact, and store/enterprise signing limits before adopting.
- [ ] **Flash storage budget verified:** Total model payload fits within `450–650 MB` on target tablets with headroom for atomic OTA staging (temporary file + backup during swap).
- [ ] **OTA update integrity verified:**
  - [ ] SHA-256 checksum enforced by `OtaModelUpdater` prior to swap.
  - [ ] `base_model_version` tag compatibility enforced before activating dynamic LoRA adapters.
  - [ ] Atomic POSIX `rename` swap + backup fallback verified on simulated power loss / corrupt file.
  - [ ] `bsdiff` disabled for offline-merged re-quantized `Q4_K_M` GGUF files (quarterly full-weight refresh schedule confirmed).
- [ ] **Android 15+ 16 KB ELF page alignment verified:**
  - [ ] Built with NDK r28+, `-Wl,-z,max-page-size=16384`, and `useLegacyPackaging = false`.
  - [ ] Runtime page size check (`sysconf(_SC_PAGESIZE)`) confirmed on device.
  - [ ] Release bundle passes `zipalign -c -P 16 -v 4 <app>.apk`.
- [ ] **Zero-connectivity cold launch verified:** Fresh install launches and runs offline with airplane mode enabled (zero cloud runtime calls, zero mandatory first-launch downloads).

---

## 3. InfoSec & Legal Sign-Off

- [ ] **Zero raw audio persistence:** Confirm `PlatformAudioInputAdapter` and native STT/VAD buffers exist in memory only and never write PCM/WAV files to disk or crash dumps.
- [ ] **PII redaction verified:** Host `PiiRedactor` tested against real-format sensitive strings (names with Turkish diacritics/suffixes such as `"Ahmet Yılmaz'a"`, reference/PNR codes, emails, phone numbers) before any call to `TelemetryStore.recordDelta()`.
- [ ] **Encrypted telemetry store verified:**
  - [ ] `SqlCipherTelemetryStore` backed by hardware Keystore (Android) / Keychain (iOS) key provider.
  - [ ] 7-day TTL purge verified automatically on old un-synced rows.
  - [ ] Immediate deletion verified after upload via `markSynced()`.
- [ ] **No secrets, weights, or binaries in VCS:** Confirm `./scripts/verify_workspace.sh` passes the `git ls-files` exclusion check.
- [ ] **Open-source & model license review complete:** Legal approval recorded for Qwen3 0.6B (Apache 2.0), `llama.cpp`, STT engine (`whisper.cpp` or `sherpa_onnx`), Silero VAD, and any fine-tuning dataset provenance.
- [ ] **Kill-switch & rollback drill complete:**
  - [ ] Remote `killSwitchEnabled` flag disables voice mutations cleanly (`VoiceRejected` emitted, manual UI unaffected).
  - [ ] `RollbackWatchdog` reverts to last-known-good artifact on load failure and when rolling Voice Edit Rate exceeds `15%`.
- [ ] **Human-in-the-loop safety verified:** Zero voice paths commit mutations autonomously; every actionable utterance passes through `GlanceAndTapDraftSheet`, `LowConfidenceQuickPickChips`, or `VoiceRejectedRetryBar`.

---

## 4. 75–85 dB(A) Acoustic QA Check (A/B)

- [ ] **Mandatory PTT enforced:** No always-on wake word active in high-noise environments (75–85 dB(A) ambient).
- [ ] **Cabin guardrails validated on hardware:**
  - [ ] `< 300 ms` accidental-tap bounce filter discards taps cleanly.
  - [ ] `12–15 s` max utterance duration triggers haptic auto-stop and clean handoff.
  - [ ] Active Key (Samsung Tab Active5) and Bluetooth headset PTT press/release trigger `startPtt()`/`stopPtt()` exactly once per hold (OS key-repeat debounced).
  - [ ] Headset routing priority verified: Bluetooth > wired > built-in mic, with graceful disconnect fallback.
  - [ ] OS audio-focus interruption (call, alarm, intercom prompt) aborts capture and emits `VoiceRejected(reason: audioInterrupted)` with Retry/Quick Edit.
  - [ ] AGC clipping guard tested against loud/close-mic speech without distorting STT output.
- [ ] **A/B noise suppression comparison:** Run `benchmarks/hardware_poc/corpus_v1.json` (10 TR + 10 EN + 10 code-switched) under 75–85 dB(A) noise recording with:
  - **Arm A:** `CabinNoiseSuppressor` disabled (raw 16 kHz PCM + Silero VAD).
  - **Arm B:** `CabinNoiseSuppressor` enabled (front-end suppression + Silero VAD).
  - Record WER/tool accuracy, slot accuracy, and latency delta; pick the winning default.
- [ ] **Turkish/English code-switch QA:** Verify seat/location codes (`14A`, `22F`, `GALLEY_FWD`, `LAV_2L`), Turkish diacritics (`ğ, ş, ı, İ, ö, ü, ç`), and apostrophe suffixes (`"14A'ya"`, `"su'dan"`) round-trip accurately end-to-end.

---

## 5. 4 GB iPad Jetsam Sign-Off

- [ ] **Tier-1 memory profile verified:** Qwen3 0.6B (`Q3_K_M` or `IQ4_XS`, ~300–350 MB), `maxContextTokens: 512` KV cache cap, and `idleUnloadAfter: Duration(seconds: 90)`.
- [ ] **OS memory pressure forwarding verified:** `WidgetsBindingObserver.didHaveMemoryPressure` wired through `VoiceAssistantController` (`observeMemoryPressure: true`) calls `sdk.handleMemoryPressure()` and unloads idle LLM weights immediately.
- [ ] **Android RAM safety buffer confirmed:** Peak RSS leaves `> 2.5 GB` free RAM buffer on 6 GB Galaxy Tab Active5.
- [ ] **iPad stress test passed:** Zero Jetsam kills during 50+ consecutive PTT cycles combined with heavy host UI navigation, background/foreground switches, and simulated memory warnings.
- [ ] **Tier-2 fallback escalation criteria documented:** FunctionGemma 270M + LiteRT-LM remains strictly a last-resort fallback and is triggered **only** if Tier-1 `llama.cpp` experiences reproducible Jetsam kills after applying `Q3_K_M`/`IQ4_XS`, 512-token KV cap, and 90 s idle unload.

---

## 6. Post-v1 C++/Rust Extraction Trigger Criteria

Keep v1 orchestration in pure Dart (`packages/voice_assistant_core`) unless **one or more** of the following objective triggers occur post-pilot:

- [ ] **Non-Flutter native host requirement:** A committed roadmap consumer requires embedding the full 3-stage pipeline (routing, grammar compilation, entity resolution, telemetry redaction) in a Swift/Kotlin/C++ host app without a Dart runtime.
- [ ] **Measurable Dart overhead breach:** Profiling shows Dart-side preprocessing, `SchemaGbnfCompiler`, `FuzzyCatalogEntityResolver`, or Isolate marshalling consistently consumes `> 25%` of the `<= 0.4 s` pre/post + dispatch budget on target hardware.
- [ ] **Multi-runtime ABI stability:** Multiple independent native clients require a versioned C ABI (`libvoice_assistant`) decoupled from Flutter/Dart SDK upgrade cycles.
- [ ] **Memory overhead breach attributable to Dart VM:** On constrained targets (e.g., 4 GB iPad), the Dart isolate heap itself accounts for a decisive share of memory pressure after Tier-1 quantization, KV cap, and idle unload optimizations are exhausted.

---

## 7. Pilot Go / No-Go Sign-Off

| Gate | Status | Owner | Date | Evidence / Notes |
| --- | --- | --- | --- | --- |
| `T07` Hardware Benchmark Gate | PENDING | — | — | `benchmarks/hardware_poc/results_summary.md` |
| MDM Delivery & 16 KB Alignment | PENDING | — | — | APK `zipalign` + MDM test report |
| InfoSec & Legal Review | PENDING | — | — | PII test report + license sign-off |
| 75–85 dB(A) Acoustic A/B QA | PENDING | — | — | `score_results.py` A/B report |
| 4 GB iPad Jetsam Sign-Off | PENDING | — | — | Instruments / crash-free log |
| Local Workspace Verification | READY | Engineering | — | `./scripts/verify_workspace.sh` |
