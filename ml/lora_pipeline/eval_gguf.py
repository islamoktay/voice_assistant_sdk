#!/usr/bin/env python3
"""Evaluate strict JSON conformance, tool accuracy, and slot accuracy against
`benchmarks/hardware_poc/corpus_v1.json`.

Supports two modes:
  1. `--predictions <jsonl>` (standard library only): scores pre-generated
     model outputs with `{"id": "...", "raw_output": "..."}` (or `predicted_tool`
     + `predicted_args`).
  2. `--model <path.gguf> [--lora <adapter.gguf>]`: runs greedy decoding via
     `llama_cpp` (`llama-cpp-python`, imported lazily) using the exact Qwen3
     thinking-disabled prompt formatter from `generate_dataset.py`.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Sequence

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parent.parent
BENCHMARK_DIR = REPO_ROOT / "benchmarks" / "hardware_poc"

for _p in (str(HERE), str(BENCHMARK_DIR)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

import generate_dataset  # noqa: E402
import score_results  # noqa: E402

DEFAULT_CORPUS_PATH = BENCHMARK_DIR / "corpus_v1.json"


@dataclass(frozen=True)
class EvalItemResult:
    """Per-utterance conformance and accuracy evaluation outcome."""

    item_id: str
    language: str
    screen_id: str
    json_valid: bool
    schema_valid: bool
    think_leak: bool
    tool_match: bool
    slot_correct: int
    slot_total: int
    exact_match: bool
    expected_tool: str
    predicted_tool: str | None
    llm_ms: float | None
    error: str | None


@dataclass(frozen=True)
class EvalReport:
    """Aggregate evaluation report across the corpus."""

    total: int
    json_valid_count: int
    schema_valid_count: int
    think_leak_count: int
    tool_correct: int
    slot_correct: int
    slot_total: int
    exact_correct: int
    items: tuple[EvalItemResult, ...]

    @property
    def json_conformance(self) -> float:
        return self.json_valid_count / self.total if self.total else 0.0

    @property
    def schema_conformance(self) -> float:
        return self.schema_valid_count / self.total if self.total else 0.0

    @property
    def tool_accuracy(self) -> float:
        return self.tool_correct / self.total if self.total else 0.0

    @property
    def slot_accuracy(self) -> float:
        return self.slot_correct / self.slot_total if self.slot_total else 1.0

    @property
    def exact_accuracy(self) -> float:
        return self.exact_correct / self.total if self.total else 0.0


def load_corpus(path: Path = DEFAULT_CORPUS_PATH) -> list[dict[str, Any]]:
    """Load and minimally validate `corpus_v1.json`."""
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, list) or not data:
        raise ValueError(f"Corpus at {path} must be a non-empty JSON array.")
    return data


def _strip_optional_empty_think(raw: str, *, allow_empty_think: bool) -> str:
    text = raw.strip()
    if allow_empty_think and text.startswith(generate_dataset.EMPTY_THINK_PREFILL.strip()):
        prefix = generate_dataset.EMPTY_THINK_PREFILL
        if text.startswith(prefix):
            return text[len(prefix) :].strip()
        stripped_prefix = prefix.strip()
        return text[len(stripped_prefix) :].strip()
    return text


def evaluate_raw_prediction(
    corpus_item: dict[str, Any],
    raw_output: str,
    *,
    llm_ms: float | None = None,
    strip_empty_think: bool = False,
) -> EvalItemResult:
    """Validate one raw model output string against a corpus item."""
    item_id = str(corpus_item["id"])
    language = str(corpus_item["language"])
    screen_id = str(corpus_item["screen_id"])
    expected_tool = str(corpus_item["expected_tool"])
    expected_args = dict(corpus_item["expected_args"])
    slot_total = len(expected_args)

    cleaned = _strip_optional_empty_think(
        raw_output, allow_empty_think=strip_empty_think
    )
    think_leak = "<think>" in cleaned or "</think>" in cleaned

    try:
        parsed = json.loads(cleaned)
    except json.JSONDecodeError as exc:
        return EvalItemResult(
            item_id=item_id,
            language=language,
            screen_id=screen_id,
            json_valid=False,
            schema_valid=False,
            think_leak=think_leak,
            tool_match=False,
            slot_correct=0,
            slot_total=slot_total,
            exact_match=False,
            expected_tool=expected_tool,
            predicted_tool=None,
            llm_ms=llm_ms,
            error=f"Invalid JSON: {exc}",
        )

    if (
        not isinstance(parsed, dict)
        or set(parsed.keys()) != {"tool", "args"}
        or not isinstance(parsed.get("tool"), str)
        or not isinstance(parsed.get("args"), dict)
    ):
        return EvalItemResult(
            item_id=item_id,
            language=language,
            screen_id=screen_id,
            json_valid=True,
            schema_valid=False,
            think_leak=think_leak,
            tool_match=False,
            slot_correct=0,
            slot_total=slot_total,
            exact_match=False,
            expected_tool=expected_tool,
            predicted_tool=None,
            llm_ms=llm_ms,
            error='Envelope must be exactly {"tool": str, "args": dict}.',
        )

    predicted_tool = str(parsed["tool"])
    predicted_args: dict[str, Any] = parsed["args"]
    schema_errors = generate_dataset.validate_tool_call(
        screen_id, predicted_tool, predicted_args
    )
    schema_valid = not schema_errors

    tool_match = predicted_tool == expected_tool
    if tool_match and slot_total > 0:
        slot_correct = sum(
            1
            for key, expected_val in expected_args.items()
            if key in predicted_args
            and score_results.values_equal(expected_val, predicted_args[key])
        )
    else:
        slot_correct = 0

    exact_match = (
        not think_leak
        and schema_valid
        and tool_match
        and score_results.values_equal(expected_args, predicted_args)
    )

    return EvalItemResult(
        item_id=item_id,
        language=language,
        screen_id=screen_id,
        json_valid=True,
        schema_valid=schema_valid,
        think_leak=think_leak,
        tool_match=tool_match,
        slot_correct=slot_correct,
        slot_total=slot_total,
        exact_match=exact_match,
        expected_tool=expected_tool,
        predicted_tool=predicted_tool,
        llm_ms=llm_ms,
        error="; ".join(schema_errors) if schema_errors else None,
    )


def summarize_results(items: Sequence[EvalItemResult]) -> EvalReport:
    """Aggregate per-item results into an `EvalReport`."""
    return EvalReport(
        total=len(items),
        json_valid_count=sum(1 for item in items if item.json_valid),
        schema_valid_count=sum(1 for item in items if item.schema_valid),
        think_leak_count=sum(1 for item in items if item.think_leak),
        tool_correct=sum(1 for item in items if item.tool_match),
        slot_correct=sum(item.slot_correct for item in items),
        slot_total=sum(item.slot_total for item in items),
        exact_correct=sum(1 for item in items if item.exact_match),
        items=tuple(items),
    )


def evaluate_predictions_jsonl(
    corpus: Sequence[dict[str, Any]],
    predictions_path: Path,
    *,
    strip_empty_think: bool = False,
) -> EvalReport:
    """Score a pre-generated predictions JSONL file against `corpus`."""
    by_id: dict[str, dict[str, Any]] = {}
    with predictions_path.open("r", encoding="utf-8") as handle:
        for line_no, raw_line in enumerate(handle, start=1):
            stripped = raw_line.strip()
            if not stripped:
                continue
            try:
                row = json.loads(stripped)
            except json.JSONDecodeError as exc:
                raise ValueError(f"Line {line_no}: invalid JSON: {exc}") from exc
            if not isinstance(row, dict) or "id" not in row:
                raise ValueError(f"Line {line_no}: prediction row must have 'id'.")
            by_id[str(row["id"])] = row

    results: list[EvalItemResult] = []
    for item in corpus:
        item_id = str(item["id"])
        pred_row = by_id.get(item_id)
        if pred_row is None:
            results.append(
                EvalItemResult(
                    item_id=item_id,
                    language=str(item["language"]),
                    screen_id=str(item["screen_id"]),
                    json_valid=False,
                    schema_valid=False,
                    think_leak=False,
                    tool_match=False,
                    slot_correct=0,
                    slot_total=len(item["expected_args"]),
                    exact_match=False,
                    expected_tool=str(item["expected_tool"]),
                    predicted_tool=None,
                    llm_ms=None,
                    error=f"Missing prediction for id '{item_id}'.",
                )
            )
            continue

        llm_raw = pred_row.get("llm_ms")
        llm_ms = float(llm_raw) if isinstance(llm_raw, (int, float)) else None
        if "raw_output" in pred_row:
            raw_output = str(pred_row["raw_output"])
        elif "predicted_tool" in pred_row and "predicted_args" in pred_row:
            raw_output = json.dumps(
                {
                    "tool": pred_row["predicted_tool"],
                    "args": pred_row["predicted_args"],
                },
                ensure_ascii=False,
                separators=(",", ":"),
            )
        else:
            raise ValueError(
                f"Prediction '{item_id}' must include 'raw_output' or "
                "('predicted_tool' + 'predicted_args')."
            )
        results.append(
            evaluate_raw_prediction(
                item,
                raw_output,
                llm_ms=llm_ms,
                strip_empty_think=strip_empty_think,
            )
        )

    return summarize_results(results)


def evaluate_gguf_model(
    corpus: Sequence[dict[str, Any]],
    model_path: Path,
    *,
    lora_path: Path | None = None,
    n_ctx: int = 512,
    n_threads: int = 4,
    max_tokens: int = 160,
    write_jsonl_path: Path | None = None,
) -> EvalReport:
    """Run live greedy evaluation against a local GGUF model via `llama_cpp`."""
    from llama_cpp import Llama  # type: ignore[import-not-found]

    llm_kwargs: dict[str, Any] = {
        "model_path": str(model_path),
        "n_ctx": n_ctx,
        "n_threads": n_threads,
        "verbose": False,
    }
    if lora_path is not None:
        llm_kwargs["lora_path"] = str(lora_path)
    llm = Llama(**llm_kwargs)

    results: list[EvalItemResult] = []
    exported_rows: list[dict[str, Any]] = []
    for item in corpus:
        prompt = generate_dataset.format_prompt(
            str(item["screen_id"]),
            str(item["transcript"]),
            disable_thinking_mode=True,
        )
        t0 = time.perf_counter()
        completion = llm(
            prompt,
            max_tokens=max_tokens,
            temperature=0.0,
            stop=[generate_dataset.IM_END],
        )
        elapsed_ms = (time.perf_counter() - t0) * 1000.0
        raw_output = str(completion["choices"][0]["text"])
        result = evaluate_raw_prediction(item, raw_output, llm_ms=elapsed_ms)
        results.append(result)
        exported_rows.append(
            {
                "id": result.item_id,
                "language": result.language,
                "raw_output": raw_output,
                "llm_ms": round(elapsed_ms, 2),
                "expected_tool": result.expected_tool,
                "predicted_tool": result.predicted_tool,
            }
        )

    if write_jsonl_path is not None:
        write_jsonl_path.parent.mkdir(parents=True, exist_ok=True)
        with write_jsonl_path.open("w", encoding="utf-8") as handle:
            for row in exported_rows:
                handle.write(json.dumps(row, ensure_ascii=False))
                handle.write("\n")

    return summarize_results(results)


def render_markdown_report(report: EvalReport) -> str:
    """Render evaluation summary and failure list as Markdown."""
    lines = [
        "## LoRA / GGUF Evaluation Report",
        "",
        "| Metric | Count / Total | Rate |",
        "| --- | ---: | ---: |",
        (
            f"| Strict JSON Conformance | {report.json_valid_count} / {report.total} "
            f"| {report.json_conformance * 100.0:.1f}% |"
        ),
        (
            f"| Schema Conformance | {report.schema_valid_count} / {report.total} "
            f"| {report.schema_conformance * 100.0:.1f}% |"
        ),
        (
            f"| `<think>` Leakage | {report.think_leak_count} / {report.total} "
            f"| {(report.think_leak_count / report.total * 100.0) if report.total else 0.0:.1f}% |"
        ),
        (
            f"| Tool Accuracy | {report.tool_correct} / {report.total} "
            f"| {report.tool_accuracy * 100.0:.1f}% |"
        ),
        (
            f"| Slot Accuracy | {report.slot_correct} / {report.slot_total} "
            f"| {report.slot_accuracy * 100.0:.1f}% |"
        ),
        (
            f"| Exact Match (Tool + Args) | {report.exact_correct} / {report.total} "
            f"| {report.exact_accuracy * 100.0:.1f}% |"
        ),
    ]

    by_lang: dict[str, list[EvalItemResult]] = {}
    for item in report.items:
        by_lang.setdefault(item.language, []).append(item)

    if by_lang:
        lines.extend(
            [
                "",
                "### Breakdown by Language",
                "",
                "| Language | N | JSON OK | Tool Acc | Slot Acc | Exact Match |",
                "| --- | ---: | ---: | ---: | ---: | ---: |",
            ]
        )
        for lang in sorted(by_lang):
            bucket = by_lang[lang]
            n = len(bucket)
            s_ok = sum(b.slot_correct for b in bucket)
            s_tot = sum(b.slot_total for b in bucket)
            s_rate = (s_ok / s_tot * 100.0) if s_tot else 100.0
            lines.append(
                f"| {lang} | {n} | "
                f"{sum(1 for b in bucket if b.json_valid) / n * 100.0:.1f}% | "
                f"{sum(1 for b in bucket if b.tool_match) / n * 100.0:.1f}% | "
                f"{s_rate:.1f}% | "
                f"{sum(1 for b in bucket if b.exact_match) / n * 100.0:.1f}% |"
            )

    failures = [item for item in report.items if not item.exact_match]
    if failures:
        lines.extend(
            [
                "",
                "### Mismatches / Failures",
                "",
                "| ID | Lang | Expected | Predicted | JSON | Schema | Think Leak | Error |",
                "| --- | --- | --- | --- | :---: | :---: | :---: | --- |",
            ]
        )
        for item in failures:
            lines.append(
                f"| {item.item_id} | {item.language} | {item.expected_tool} | "
                f"{item.predicted_tool or '—'} | "
                f"{'OK' if item.json_valid else 'FAIL'} | "
                f"{'OK' if item.schema_valid else 'FAIL'} | "
                f"{'YES' if item.think_leak else 'no'} | "
                f"{item.error or ''} |"
            )

    return "\n".join(lines) + "\n"


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Validate GGUF/LoRA JSON conformance, tool accuracy, and slot accuracy."
    )
    parser.add_argument(
        "--corpus",
        type=Path,
        default=DEFAULT_CORPUS_PATH,
        help=f"Path to corpus JSON (default: {DEFAULT_CORPUS_PATH}).",
    )
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--predictions",
        type=Path,
        help="Path to pre-generated predictions JSONL (no llama_cpp required).",
    )
    mode.add_argument(
        "--model",
        type=Path,
        help="Path to local GGUF model file for live evaluation via llama_cpp.",
    )
    parser.add_argument(
        "--lora",
        type=Path,
        default=None,
        help="Optional GGUF LoRA adapter path when using --model.",
    )
    parser.add_argument(
        "--n-ctx",
        type=int,
        default=512,
        help="Context window size for --model (default: 512).",
    )
    parser.add_argument(
        "--n-threads",
        type=int,
        default=4,
        help="CPU threads for --model (default: 4).",
    )
    parser.add_argument(
        "--max-tokens",
        type=int,
        default=160,
        help="Max tokens to generate per utterance for --model (default: 160).",
    )
    parser.add_argument(
        "--strip-empty-think",
        action="store_true",
        help="Strip a leading empty `<think>\\n\\n</think>\\n` prefix in --predictions.",
    )
    parser.add_argument(
        "--write-jsonl",
        type=Path,
        default=None,
        help="Optional path to save raw model predictions JSONL in --model mode.",
    )
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=None,
        help="Optional path to write the Markdown evaluation report.",
    )
    parser.add_argument(
        "--fail-under-json",
        type=float,
        default=0.0,
        help="Exit 1 if strict JSON conformance rate (0..1) is below threshold.",
    )
    parser.add_argument(
        "--fail-under-tool",
        type=float,
        default=0.0,
        help="Exit 1 if tool accuracy (0..1) is below threshold.",
    )
    parser.add_argument(
        "--fail-under-slot",
        type=float,
        default=0.0,
        help="Exit 1 if slot accuracy (0..1) is below threshold.",
    )
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """CLI entrypoint."""
    args = _build_parser().parse_args(argv)
    try:
        corpus = load_corpus(args.corpus)
        if args.predictions is not None:
            report = evaluate_predictions_jsonl(
                corpus,
                args.predictions,
                strip_empty_think=args.strip_empty_think,
            )
        else:
            report = evaluate_gguf_model(
                corpus,
                args.model,
                lora_path=args.lora,
                n_ctx=args.n_ctx,
                n_threads=args.n_threads,
                max_tokens=args.max_tokens,
                write_jsonl_path=args.write_jsonl,
            )
    except ImportError as exc:
        print(
            f"Missing dependency for live GGUF evaluation: {exc}\n"
            "Install llama-cpp-python or pass --predictions <file.jsonl>.",
            file=sys.stderr,
        )
        return 1
    except (OSError, ValueError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2

    markdown = render_markdown_report(report)
    print(markdown, end="")
    if args.output is not None:
        args.output.write_text(markdown, encoding="utf-8")

    failed = (
        report.json_conformance < args.fail_under_json
        or report.tool_accuracy < args.fail_under_tool
        or report.slot_accuracy < args.fail_under_slot
    )
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
