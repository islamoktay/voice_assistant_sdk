#!/usr/bin/env python3
"""Unsloth/PEFT LoRA fine-tuning recipe for Qwen3 0.6B (thinking disabled).

Configures LoRA with `alpha=32`, `target_modules=["q_proj", "v_proj"]`, and
rank `--rank` (`8` or `16`, default `16` until T07 locks a final value). Pass
`--merge` to merge the trained LoRA adapter into the base model offline.

Standard-library Python 3 is enough for `--dry-run` dataset & config validation;
ML libraries (`unsloth`, `transformers`, `peft`, `trl`, `datasets`, `torch`)
are imported lazily only when training runs.
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Sequence

DEFAULT_BASE_MODEL = "Qwen/Qwen3-0.6B"
DEFAULT_ALPHA = 32
DEFAULT_RANK = 16
SUPPORTED_RANKS: tuple[int, ...] = (8, 16)
DEFAULT_TARGET_MODULES: tuple[str, ...] = ("q_proj", "v_proj")
EMPTY_THINK_PREFILL = "<think>\n\n</think>\n"


@dataclass(frozen=True)
class TrainingConfig:
    """Resolved LoRA fine-tuning and optional offline-merge configuration."""

    train_file: str
    output_dir: str
    base_model: str
    rank: int
    alpha: int
    target_modules: tuple[str, ...]
    lora_dropout: float
    merge: bool
    merged_output_dir: str
    export_gguf: bool
    quantization: str
    backend: str
    max_seq_length: int
    epochs: float
    learning_rate: float
    batch_size: int
    gradient_accumulation_steps: int
    warmup_ratio: float
    seed: int


@dataclass(frozen=True)
class DatasetSummary:
    """Validation stats for a ChatML JSONL training file."""

    total_rows: int
    thinking_disabled_rows: int
    valid_json_rows: int
    language_counts: dict[str, int]


def validate_dataset_jsonl(path: Path) -> DatasetSummary:
    """Validate that a JSONL dataset obeys Qwen3 thinking-disabled format."""
    total = 0
    thinking_ok = 0
    json_ok = 0
    lang_counts: dict[str, int] = {}

    with path.open("r", encoding="utf-8") as handle:
        for line_no, raw_line in enumerate(handle, start=1):
            stripped = raw_line.strip()
            if not stripped:
                continue
            try:
                record = json.loads(stripped)
            except json.JSONDecodeError as exc:
                raise ValueError(f"Line {line_no}: invalid JSON: {exc}") from exc
            if not isinstance(record, dict):
                raise ValueError(f"Line {line_no}: expected JSON object.")
            text = record.get("text")
            if not isinstance(text, str) or not text.strip():
                raise ValueError(f"Line {line_no}: missing non-empty 'text' field.")
            if EMPTY_THINK_PREFILL not in text:
                raise ValueError(
                    f"Line {line_no}: missing thinking-disabled prefill "
                    f"{EMPTY_THINK_PREFILL!r}."
                )
            after_think = text.split(EMPTY_THINK_PREFILL, 1)[1]
            json_payload = after_think.split("<|im_end|>", 1)[0].strip()
            try:
                parsed = json.loads(json_payload)
            except json.JSONDecodeError as exc:
                raise ValueError(
                    f"Line {line_no}: assistant JSON payload invalid: {exc}"
                ) from exc
            if (
                not isinstance(parsed, dict)
                or set(parsed.keys()) != {"tool", "args"}
                or not isinstance(parsed["tool"], str)
                or not isinstance(parsed["args"], dict)
            ):
                raise ValueError(
                    f"Line {line_no}: assistant JSON must have exact keys "
                    "{'tool': str, 'args': dict}."
                )

            total += 1
            thinking_ok += 1
            json_ok += 1
            lang = record.get("language")
            if isinstance(lang, str):
                lang_counts[lang] = lang_counts.get(lang, 0) + 1

    if total == 0:
        raise ValueError(f"Dataset file {path} contains no records.")

    return DatasetSummary(
        total_rows=total,
        thinking_disabled_rows=thinking_ok,
        valid_json_rows=json_ok,
        language_counts=lang_counts,
    )


def resolve_training_config(args: argparse.Namespace) -> TrainingConfig:
    """Validate CLI args and build an immutable `TrainingConfig`."""
    if args.rank not in SUPPORTED_RANKS:
        raise ValueError(
            f"Unsupported LoRA rank {args.rank}. Expected one of {SUPPORTED_RANKS}."
        )
    if args.alpha <= 0:
        raise ValueError(f"alpha must be > 0, got {args.alpha}")
    if args.max_seq_length < 128:
        raise ValueError(f"max_seq_length must be >= 128, got {args.max_seq_length}")
    if args.epochs <= 0:
        raise ValueError(f"epochs must be > 0, got {args.epochs}")
    if args.learning_rate <= 0:
        raise ValueError(f"learning_rate must be > 0, got {args.learning_rate}")
    if args.batch_size < 1 or args.gradient_accumulation_steps < 1:
        raise ValueError("batch_size and gradient_accumulation_steps must be >= 1.")

    target_modules = tuple(
        part.strip() for part in args.target_modules.split(",") if part.strip()
    )
    if not target_modules:
        raise ValueError("target_modules must specify at least one module.")

    merged_dir = (
        str(args.merged_output_dir)
        if args.merged_output_dir is not None
        else str(Path(args.output_dir) / "merged")
    )

    return TrainingConfig(
        train_file=str(args.train_file),
        output_dir=str(args.output_dir),
        base_model=str(args.base_model),
        rank=int(args.rank),
        alpha=int(args.alpha),
        target_modules=target_modules,
        lora_dropout=float(args.lora_dropout),
        merge=bool(args.merge),
        merged_output_dir=merged_dir,
        export_gguf=bool(args.export_gguf),
        quantization=str(args.quantization),
        backend=str(args.backend),
        max_seq_length=int(args.max_seq_length),
        epochs=float(args.epochs),
        learning_rate=float(args.learning_rate),
        batch_size=int(args.batch_size),
        gradient_accumulation_steps=int(args.gradient_accumulation_steps),
        warmup_ratio=float(args.warmup_ratio),
        seed=int(args.seed),
    )


def _train_with_unsloth(config: TrainingConfig) -> None:
    from datasets import load_dataset  # type: ignore[import-not-found]
    from trl import SFTConfig, SFTTrainer  # type: ignore[import-not-found]
    from unsloth import FastLanguageModel  # type: ignore[import-not-found]

    model, tokenizer = FastLanguageModel.from_pretrained(
        model_name=config.base_model,
        max_seq_length=config.max_seq_length,
        dtype=None,
        load_in_4bit=False,
    )
    model = FastLanguageModel.get_peft_model(
        model,
        r=config.rank,
        lora_alpha=config.alpha,
        target_modules=list(config.target_modules),
        lora_dropout=config.lora_dropout,
        bias="none",
        use_gradient_checkpointing="unsloth",
        random_state=config.seed,
    )

    dataset = load_dataset("json", data_files=config.train_file, split="train")
    sft_args = SFTConfig(
        output_dir=config.output_dir,
        dataset_text_field="text",
        max_seq_length=config.max_seq_length,
        num_train_epochs=config.epochs,
        per_device_train_batch_size=config.batch_size,
        gradient_accumulation_steps=config.gradient_accumulation_steps,
        learning_rate=config.learning_rate,
        warmup_ratio=config.warmup_ratio,
        lr_scheduler_type="cosine",
        logging_steps=10,
        save_strategy="epoch",
        seed=config.seed,
        report_to="none",
    )
    trainer = SFTTrainer(
        model=model,
        tokenizer=tokenizer,
        train_dataset=dataset,
        args=sft_args,
    )
    trainer.train()

    output_path = Path(config.output_dir)
    output_path.mkdir(parents=True, exist_ok=True)
    model.save_pretrained(str(output_path))
    tokenizer.save_pretrained(str(output_path))
    print(f"Saved LoRA adapter to {output_path}")

    if config.merge:
        merged_path = Path(config.merged_output_dir)
        merged_path.mkdir(parents=True, exist_ok=True)
        model.save_pretrained_merged(
            str(merged_path),
            tokenizer,
            save_method="merged_16bit",
        )
        print(f"Saved offline-merged fp16 model to {merged_path}")

    if config.export_gguf:
        gguf_dir = Path(config.merged_output_dir) / "gguf"
        gguf_dir.mkdir(parents=True, exist_ok=True)
        model.save_pretrained_gguf(
            str(gguf_dir),
            tokenizer,
            quantization_method=config.quantization,
        )
        print(
            f"Exported GGUF ({config.quantization}) to {gguf_dir}. "
            "Note: do NOT distribute bsdiff patches for quantized merged GGUFs."
        )


def _train_with_peft(config: TrainingConfig) -> None:
    import torch  # type: ignore[import-not-found]
    from datasets import load_dataset  # type: ignore[import-not-found]
    from peft import LoraConfig, get_peft_model  # type: ignore[import-not-found]
    from transformers import AutoModelForCausalLM, AutoTokenizer  # type: ignore[import-not-found]
    from trl import SFTConfig, SFTTrainer  # type: ignore[import-not-found]

    dtype = torch.bfloat16 if torch.cuda.is_available() else torch.float32
    tokenizer = AutoTokenizer.from_pretrained(config.base_model)
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token

    base_model = AutoModelForCausalLM.from_pretrained(
        config.base_model,
        torch_dtype=dtype,
    )
    lora_config = LoraConfig(
        r=config.rank,
        lora_alpha=config.alpha,
        target_modules=list(config.target_modules),
        lora_dropout=config.lora_dropout,
        bias="none",
        task_type="CAUSAL_LM",
    )
    model = get_peft_model(base_model, lora_config)
    model.print_trainable_parameters()

    dataset = load_dataset("json", data_files=config.train_file, split="train")
    sft_args = SFTConfig(
        output_dir=config.output_dir,
        dataset_text_field="text",
        max_seq_length=config.max_seq_length,
        num_train_epochs=config.epochs,
        per_device_train_batch_size=config.batch_size,
        gradient_accumulation_steps=config.gradient_accumulation_steps,
        learning_rate=config.learning_rate,
        warmup_ratio=config.warmup_ratio,
        lr_scheduler_type="cosine",
        logging_steps=10,
        save_strategy="epoch",
        seed=config.seed,
        report_to="none",
    )
    trainer = SFTTrainer(
        model=model,
        processing_class=tokenizer,
        train_dataset=dataset,
        args=sft_args,
    )
    trainer.train()

    output_path = Path(config.output_dir)
    output_path.mkdir(parents=True, exist_ok=True)
    model.save_pretrained(str(output_path))
    tokenizer.save_pretrained(str(output_path))
    print(f"Saved PEFT LoRA adapter to {output_path}")

    if config.merge:
        merged_model = model.merge_and_unload()
        merged_path = Path(config.merged_output_dir)
        merged_path.mkdir(parents=True, exist_ok=True)
        merged_model.save_pretrained(str(merged_path))
        tokenizer.save_pretrained(str(merged_path))
        print(f"Saved offline-merged model to {merged_path}")

    if config.export_gguf:
        print(
            "Note: PEFT backend does not directly write GGUF. Convert the "
            "adapter (convert_lora_to_gguf.py) or merged weights "
            "(convert_hf_to_gguf.py + llama-quantize) using stock llama.cpp.",
            file=sys.stderr,
        )


def _select_backend(requested: str) -> str:
    if requested != "auto":
        return requested
    try:
        import unsloth  # type: ignore[import-not-found]  # noqa: F401
    except ImportError:
        return "peft"
    return "unsloth"


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Fine-tune Qwen3 0.6B with LoRA (thinking mode disabled)."
    )
    parser.add_argument(
        "--train-file",
        type=Path,
        default=Path("ml/lora_pipeline/data/train.jsonl"),
        help="Path to JSONL dataset generated by generate_dataset.py.",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path("ml/lora_pipeline/output/qwen3_0_6b_lora"),
        help="Directory for LoRA adapter checkpoints.",
    )
    parser.add_argument(
        "--base-model",
        type=str,
        default=DEFAULT_BASE_MODEL,
        help=f"Base Hugging Face model id or local path (default: {DEFAULT_BASE_MODEL}).",
    )
    parser.add_argument(
        "--rank",
        type=int,
        default=DEFAULT_RANK,
        choices=SUPPORTED_RANKS,
        help="LoRA rank r (8 or 16; default: 16 until T07 locks value).",
    )
    parser.add_argument(
        "--alpha",
        type=int,
        default=DEFAULT_ALPHA,
        help=f"LoRA alpha scaling factor (default: {DEFAULT_ALPHA}).",
    )
    parser.add_argument(
        "--target-modules",
        type=str,
        default=",".join(DEFAULT_TARGET_MODULES),
        help="Comma-separated target linear modules (default: q_proj,v_proj).",
    )
    parser.add_argument(
        "--lora-dropout",
        type=float,
        default=0.05,
        help="LoRA dropout probability (default: 0.05).",
    )
    parser.add_argument(
        "--merge",
        action="store_true",
        help="Merge trained LoRA weights into the base model offline.",
    )
    parser.add_argument(
        "--merged-output-dir",
        type=Path,
        default=None,
        help="Destination directory for offline-merged model (default: <output-dir>/merged).",
    )
    parser.add_argument(
        "--export-gguf",
        action="store_true",
        help="Export GGUF after training (Unsloth backend directly).",
    )
    parser.add_argument(
        "--quantization",
        type=str,
        default="q4_k_m",
        help="GGUF quantization method for --export-gguf (default: q4_k_m).",
    )
    parser.add_argument(
        "--backend",
        choices=("auto", "unsloth", "peft"),
        default="auto",
        help="Training backend (default: auto, prefers Unsloth when installed).",
    )
    parser.add_argument(
        "--max-seq-length",
        type=int,
        default=512,
        help="Max sequence length / KV cache budget (default: 512).",
    )
    parser.add_argument(
        "--epochs",
        type=float,
        default=3.0,
        help="Number of training epochs (default: 3.0).",
    )
    parser.add_argument(
        "--learning-rate",
        type=float,
        default=2e-4,
        help="AdamW learning rate (default: 2e-4).",
    )
    parser.add_argument(
        "--batch-size",
        type=int,
        default=8,
        help="Per-device train batch size (default: 8).",
    )
    parser.add_argument(
        "--gradient-accumulation-steps",
        type=int,
        default=4,
        help="Gradient accumulation steps (default: 4).",
    )
    parser.add_argument(
        "--warmup-ratio",
        type=float,
        default=0.05,
        help="Linear warmup ratio (default: 0.05).",
    )
    parser.add_argument(
        "--seed",
        type=int,
        default=42,
        help="Random seed (default: 42).",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Validate dataset and print resolved config without training.",
    )
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """CLI entrypoint."""
    args = _build_parser().parse_args(argv)
    try:
        config = resolve_training_config(args)
        summary = validate_dataset_jsonl(Path(config.train_file))
    except (OSError, ValueError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2

    if args.dry_run:
        payload = {
            "config": asdict(config),
            "dataset": asdict(summary),
        }
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 0

    backend = _select_backend(config.backend)
    try:
        if backend == "unsloth":
            _train_with_unsloth(config)
        else:
            _train_with_peft(config)
    except ImportError as exc:
        print(
            f"Missing training dependency for backend '{backend}': {exc}\n"
            "Install unsloth or transformers+peft+trl+datasets+torch, or run "
            "with --dry-run to verify dataset and hyperparameters.",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
