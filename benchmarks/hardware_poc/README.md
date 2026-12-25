# Phase 1 Hardware PoC Benchmark Harness

Reusable bilingual utterance corpus and latency/accuracy scoring harness for Phase 1 on-device benchmarking (**T07**), targeting:

- **Primary Android device:** Samsung Galaxy Tab Active5 (Exynos 1380 — 4× Cortex-A78 @ 2.4 GHz + 4× Cortex-A55 @ 2.0 GHz, 6 GB RAM)
- **Memory-constrained iOS target:** 4 GB iPad (Jetsam validation)

> Do **not** commit model weights (`.gguf`, `.onnx`, `.bin`), native binaries, or raw audio recordings into this directory.

## Corpus (`corpus_v1.json`)

30 representative cabin-crew utterances formatted as a top-level JSON array:

| Bucket | Count | Coverage |
| --- | ---: | --- |
| Pure Turkish (`tr`) | 10 | Short 1–2 s clips, Turkish diacritics & suffixes, `14A`/`18C`/`19A`/`22F`, `GALLEY_FWD`/`LAV_2L`, multi-seat order, out-of-domain `reject_action` |
| Pure English (`en`) | 10 | Short 1–2 s clips, `14A`/`18C`/`22F`, `GALLEY_FWD`/`LAV_2L`/`DOOR_1R`, multi-seat order, out-of-domain `reject_action` |
| Code-switched (`code_switched`) | 10 | Mixed TR/EN phrases with suffixes (`screen'i`, `14A'ya`, `stock'tan`, `log'la`), `14A`/`18C`/`22F`/`23A`, `GALLEY_FWD`/`LAV_2L`, multi-seat orders, out-of-domain `reject_action` |

Each item contains: `id`, `language`, `category`, `short_clip`, `approx_duration_s`, `transcript`, `screen_id`, `expected_tool`, and `expected_args`.

## Budgets

| Metric | Target (p95) | Comparison |
| --- | ---: | --- |
| STT | `1500 ms` | `<=` |
| LLM | `600 ms` | `<=` |
| End-to-End (E2E) | `2500 ms` | `<` |

`llm_ms` may be `0` (or `null` when excluded from LLM-only percentiles) for Tier-1 fast-path matches that bypass the LLM.

## Benchmark JSONL Format

Produce one JSON object per line with these required fields (plus optional `id` and `language` for per-language breakdown):

```json
{"id":"tr_05","language":"tr","stt_ms":920,"llm_ms":410,"total_ms":1490,"expected_tool":"create_order","predicted_tool":"create_order","expected_args":{"orders":[{"seat":"14A","items":[{"item_name":"çay","quantity":2},{"item_name":"tost","quantity":1}]}]},"predicted_args":{"orders":[{"seat":"14A","items":[{"item_name":"çay","quantity":2},{"item_name":"tost","quantity":1}]}]},"peak_ram_mb":518.4}
```

## Usage

Score a benchmark run and print a Markdown report table (standard-library Python 3 only):

```bash
python3 benchmarks/hardware_poc/score_results.py path/to/results.jsonl
```

Optional flags:

- `--stt-budget-ms`, `--llm-budget-ms`, `--e2e-budget-ms` to override default budgets.
- `-o report.md` to write the Markdown report to a file as well as stdout.
- `--fail-on-budget` to exit with status `1` if any latency budget fails.

Run unit tests:

```bash
python3 -m unittest benchmarks/hardware_poc/test_score_results.py
```
