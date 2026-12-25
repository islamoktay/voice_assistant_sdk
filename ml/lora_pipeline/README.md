# Bilingual Synthetic Data & LoRA Fine-Tuning Pipeline

Offline training and evaluation pipeline for **Qwen3 0.6B** targeting strict JSON tool-calling on stock `llama.cpp` with **thinking mode disabled**.

> **Status note:** `T07` hardware benchmarking (Exynos 1380 & 4 GB iPad) is still pending, so the final LoRA rank (`--rank 8` vs. `--rank 16`) and dynamic LoRA vs. offline-merged `Q4_K_M` decision are not locked yet. Never commit `.gguf`, `.bin`, `.safetensors`, or generated dataset artifacts to git.

## Files

| File | Purpose |
| --- | --- |
| `generate_dataset.py` | Pure-stdlib generator producing 1,000+ ChatML JSONL pairs (40% TR, 40% EN, 20% code-switched) with simulated STT noise and `<think>\n\n</think>\n` prefill before compact JSON. |
| `train_lora.py` | Unsloth / HuggingFace PEFT LoRA recipe for Qwen3 0.6B (`alpha=32`, `q_proj`/`v_proj`, `--rank {8,16}`, optional `--merge` and `--export-gguf`). |
| `eval_gguf.py` | Strict JSON conformance, schema validation, `<think>` leakage, tool accuracy, and slot accuracy evaluator against `benchmarks/hardware_poc/corpus_v1.json`. |
| `test_generate_dataset.py` | Standard-library `unittest` suite covering dataset balance, noise, ChatML/thinking-disabled formatting, trainer dry-run config, and corpus evaluation. |

## Thinking-Disabled Invariant

Every training prompt and evaluation prompt injects the exact empty Qwen3 thinking block matching `PromptTemplateFormatter` (`packages/voice_assistant_core`):

```text
<|im_start|>assistant
<think>

</think>
{"tool":"create_order","args":{"orders":[{"seat":"14A","items":[{"item_name":"çay","quantity":2}]}]}}<|im_end|>
```

This keeps LoRA fine-tuning aligned with runtime GBNF logit masking so the model never wastes tokens or conflicts with `<think>` tags.

## Usage

### 1. Generate synthetic dataset (1,200 pairs: 480 TR / 480 EN / 240 CS)

```bash
python3 ml/lora_pipeline/generate_dataset.py \
  --total 1200 \
  --noise-rate 0.45 \
  --seed 42 \
  --output ml/lora_pipeline/data/train.jsonl \
  --val-output ml/lora_pipeline/data/val.jsonl \
  --val-ratio 0.1
```

### 2. Validate dataset & hyperparameters (`--dry-run`, no GPU required)

```bash
python3 ml/lora_pipeline/train_lora.py \
  --train-file ml/lora_pipeline/data/train.jsonl \
  --rank 16 \
  --dry-run
```

### 3. Train LoRA adapter (Unsloth preferred; falls back to PEFT)

```bash
# Dynamic LoRA r=16 (or --rank 8 for A/B comparison in T07)
python3 ml/lora_pipeline/train_lora.py \
  --train-file ml/lora_pipeline/data/train.jsonl \
  --output-dir ml/lora_pipeline/output/qwen3_r16 \
  --rank 16

# Optional offline merge into base model (+ optional GGUF export on Unsloth)
python3 ml/lora_pipeline/train_lora.py \
  --train-file ml/lora_pipeline/data/train.jsonl \
  --output-dir ml/lora_pipeline/output/qwen3_r8 \
  --rank 8 \
  --merge \
  --export-gguf \
  --quantization q4_k_m
```

> **OTA Update Rule:** Do **not** distribute `bsdiff` patches for offline-merged re-quantized `Q4_K_M` GGUF files. Ship either tiny dynamic LoRA GGUF adapters or quarterly full-weight refreshes.

### 4. Evaluate against `benchmarks/hardware_poc/corpus_v1.json`

Pre-generated predictions JSONL (no `llama-cpp-python` needed):

```bash
python3 ml/lora_pipeline/eval_gguf.py \
  --predictions path/to/predictions.jsonl \
  --fail-under-json 1.0 \
  --fail-under-tool 0.90 \
  --fail-under-slot 0.85
```

Live local GGUF evaluation (requires `llama-cpp-python`):

```bash
python3 ml/lora_pipeline/eval_gguf.py \
  --model /path/to/qwen3-0.6b-q4_k_m.gguf \
  --lora /path/to/adapter.gguf \
  --write-jsonl /tmp/eval_preds.jsonl \
  --output /tmp/eval_report.md
```

### 5. Run unit tests & syntax checks

```bash
python3 -m unittest ml/lora_pipeline/test_generate_dataset.py
python3 -m py_compile ml/lora_pipeline/generate_dataset.py ml/lora_pipeline/train_lora.py ml/lora_pipeline/eval_gguf.py
```
