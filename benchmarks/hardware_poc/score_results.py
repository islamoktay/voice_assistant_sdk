#!/usr/bin/env python3
"""Score Phase 1 hardware PoC benchmark JSONL output against latency budgets.

Standard-library Python 3 only. Reads one JSON object per line with fields:
  - stt_ms (number)
  - llm_ms (number or null when Tier-1 bypassed the LLM)
  - total_ms (number)
  - expected_tool (str)
  - predicted_tool (str)
  - expected_args (dict)
  - predicted_args (dict)
  - peak_ram_mb (number)

Optional fields:
  - id (str)
  - language (str, e.g. "tr", "en", "code_switched")
"""

from __future__ import annotations

import argparse
import json
import math
import sys
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Sequence

DEFAULT_STT_BUDGET_MS = 1500.0
DEFAULT_LLM_BUDGET_MS = 600.0
DEFAULT_E2E_BUDGET_MS = 2500.0

REQUIRED_FIELDS = (
    "stt_ms",
    "llm_ms",
    "total_ms",
    "expected_tool",
    "predicted_tool",
    "expected_args",
    "predicted_args",
    "peak_ram_mb",
)


@dataclass(frozen=True)
class BenchmarkRecord:
    """Single parsed benchmark result record."""

    stt_ms: float
    llm_ms: float | None
    total_ms: float
    expected_tool: str
    predicted_tool: str
    expected_args: dict[str, Any]
    predicted_args: dict[str, Any]
    peak_ram_mb: float
    record_id: str | None = None
    language: str | None = None


@dataclass(frozen=True)
class LatencySummary:
    """Latency percentile stats for one pipeline stage."""

    count: int
    p50_ms: float
    p95_ms: float
    budget_ms: float
    inclusive: bool
    passed: bool


@dataclass(frozen=True)
class LanguageSummary:
    """Accuracy and E2E latency stats for one language bucket."""

    language: str
    count: int
    tool_correct: int
    slot_correct: int
    slot_total: int
    exact_correct: int
    e2e_p50_ms: float
    e2e_p95_ms: float


@dataclass(frozen=True)
class BenchmarkReport:
    """Aggregate benchmark metrics and budget pass/fail status."""

    total_records: int
    stt: LatencySummary
    llm: LatencySummary
    e2e: LatencySummary
    peak_ram_max_mb: float
    tool_correct: int
    tool_accuracy: float
    slot_correct: int
    slot_total: int
    slot_accuracy: float
    exact_correct: int
    exact_accuracy: float
    all_budgets_passed: bool
    by_language: tuple[LanguageSummary, ...]


def normalize_text(value: str, *, turkish_i: bool = True) -> str:
    """Normalize text safely for Turkish and English comparisons."""
    nfc = unicodedata.normalize("NFC", value).strip()
    collapsed = " ".join(nfc.split()).replace("’", "'").replace("İ", "i")
    if turkish_i:
        collapsed = collapsed.replace("I", "ı")
    folded = collapsed.lower().replace("i\u0307", "i")
    return unicodedata.normalize("NFC", folded)


def values_equal(expected: Any, predicted: Any) -> bool:
    """Compare JSON argument values with Turkish-safe string normalization."""
    if isinstance(expected, bool) or isinstance(predicted, bool):
        return type(expected) is type(predicted) and expected == predicted
    if isinstance(expected, (int, float)) and isinstance(predicted, (int, float)):
        return math.isclose(float(expected), float(predicted), rel_tol=0.0, abs_tol=1e-9)
    if isinstance(expected, str) and isinstance(predicted, str):
        if normalize_text(expected, turkish_i=True) == normalize_text(
            predicted, turkish_i=True
        ):
            return True
        if "I" in expected or "I" in predicted:
            return normalize_text(expected, turkish_i=False) == normalize_text(
                predicted, turkish_i=False
            )
        return False
    if isinstance(expected, dict) and isinstance(predicted, dict):
        if set(expected.keys()) != set(predicted.keys()):
            return False
        return all(values_equal(expected[k], predicted[k]) for k in expected)
    if isinstance(expected, list) and isinstance(predicted, list):
        if len(expected) != len(predicted):
            return False
        return all(values_equal(e, p) for e, p in zip(expected, predicted))
    return expected == predicted


def percentile(values: Sequence[float], pct: float) -> float:
    """Compute a percentile (0..100) using linear interpolation."""
    if not values:
        return 0.0
    if not 0.0 <= pct <= 100.0:
        raise ValueError(f"Percentile must be between 0 and 100, got {pct}")
    ordered = sorted(values)
    if len(ordered) == 1:
        return float(ordered[0])
    rank = (pct / 100.0) * (len(ordered) - 1)
    low = math.floor(rank)
    high = math.ceil(rank)
    if low == high:
        return float(ordered[low])
    weight = rank - low
    return float(ordered[low] + (ordered[high] - ordered[low]) * weight)


def _as_number(raw: Any, field: str, line_no: int) -> float:
    if isinstance(raw, bool) or not isinstance(raw, (int, float)):
        raise ValueError(f"Line {line_no}: field '{field}' must be a number.")
    value = float(raw)
    if not math.isfinite(value) or value < 0.0:
        raise ValueError(
            f"Line {line_no}: field '{field}' must be a finite non-negative number."
        )
    return value


def _as_dict(raw: Any, field: str, line_no: int) -> dict[str, Any]:
    if not isinstance(raw, dict):
        raise ValueError(f"Line {line_no}: field '{field}' must be a JSON object.")
    return raw


def _as_str(raw: Any, field: str, line_no: int) -> str:
    if not isinstance(raw, str):
        raise ValueError(f"Line {line_no}: field '{field}' must be a string.")
    return raw


def load_results_jsonl(path: Path) -> list[BenchmarkRecord]:
    """Parse and validate benchmark result rows from a JSONL file."""
    records: list[BenchmarkRecord] = []
    with path.open("r", encoding="utf-8") as handle:
        for line_no, raw_line in enumerate(handle, start=1):
            stripped = raw_line.strip()
            if not stripped:
                continue
            try:
                data = json.loads(stripped)
            except json.JSONDecodeError as exc:
                raise ValueError(f"Line {line_no}: invalid JSON: {exc}") from exc
            if not isinstance(data, dict):
                raise ValueError(f"Line {line_no}: expected a JSON object.")
            missing = [field for field in REQUIRED_FIELDS if field not in data]
            if missing:
                raise ValueError(
                    f"Line {line_no}: missing required field(s): {', '.join(missing)}"
                )

            llm_raw = data["llm_ms"]
            llm_ms = None if llm_raw is None else _as_number(llm_raw, "llm_ms", line_no)

            record_id_raw = data.get("id")
            if record_id_raw is not None and not isinstance(record_id_raw, str):
                raise ValueError(f"Line {line_no}: field 'id' must be a string.")

            language_raw = data.get("language")
            if language_raw is not None and not isinstance(language_raw, str):
                raise ValueError(f"Line {line_no}: field 'language' must be a string.")

            records.append(
                BenchmarkRecord(
                    stt_ms=_as_number(data["stt_ms"], "stt_ms", line_no),
                    llm_ms=llm_ms,
                    total_ms=_as_number(data["total_ms"], "total_ms", line_no),
                    expected_tool=_as_str(data["expected_tool"], "expected_tool", line_no),
                    predicted_tool=_as_str(data["predicted_tool"], "predicted_tool", line_no),
                    expected_args=_as_dict(data["expected_args"], "expected_args", line_no),
                    predicted_args=_as_dict(data["predicted_args"], "predicted_args", line_no),
                    peak_ram_mb=_as_number(data["peak_ram_mb"], "peak_ram_mb", line_no),
                    record_id=record_id_raw,
                    language=language_raw,
                )
            )
    if not records:
        raise ValueError(f"No benchmark records found in {path}.")
    return records


def _check_budget(p95_ms: float, budget_ms: float, *, inclusive: bool) -> bool:
    return p95_ms <= budget_ms if inclusive else p95_ms < budget_ms


def _score_slots(record: BenchmarkRecord) -> tuple[int, int]:
    """Return (matched_slots, total_expected_slots) for a single record."""
    total = len(record.expected_args)
    if total == 0:
        return (0, 0)
    if record.predicted_tool != record.expected_tool:
        return (0, total)
    matched = sum(
        1
        for key, expected_value in record.expected_args.items()
        if key in record.predicted_args
        and values_equal(expected_value, record.predicted_args[key])
    )
    return (matched, total)


def _is_exact_match(record: BenchmarkRecord) -> bool:
    return record.predicted_tool == record.expected_tool and values_equal(
        record.expected_args, record.predicted_args
    )


def score_records(
    records: Sequence[BenchmarkRecord],
    *,
    stt_budget_ms: float = DEFAULT_STT_BUDGET_MS,
    llm_budget_ms: float = DEFAULT_LLM_BUDGET_MS,
    e2e_budget_ms: float = DEFAULT_E2E_BUDGET_MS,
) -> BenchmarkReport:
    """Compute latency percentiles, accuracy metrics, and budget verdicts."""
    if not records:
        raise ValueError("Cannot score an empty list of benchmark records.")

    stt_values = [r.stt_ms for r in records]
    llm_values = [r.llm_ms for r in records if r.llm_ms is not None]
    e2e_values = [r.total_ms for r in records]

    stt_p50 = percentile(stt_values, 50.0)
    stt_p95 = percentile(stt_values, 95.0)
    stt_summary = LatencySummary(
        count=len(stt_values),
        p50_ms=stt_p50,
        p95_ms=stt_p95,
        budget_ms=stt_budget_ms,
        inclusive=True,
        passed=_check_budget(stt_p95, stt_budget_ms, inclusive=True),
    )

    llm_p50 = percentile(llm_values, 50.0)
    llm_p95 = percentile(llm_values, 95.0)
    llm_passed = (
        True
        if not llm_values
        else _check_budget(llm_p95, llm_budget_ms, inclusive=True)
    )
    llm_summary = LatencySummary(
        count=len(llm_values),
        p50_ms=llm_p50,
        p95_ms=llm_p95,
        budget_ms=llm_budget_ms,
        inclusive=True,
        passed=llm_passed,
    )

    e2e_p50 = percentile(e2e_values, 50.0)
    e2e_p95 = percentile(e2e_values, 95.0)
    e2e_summary = LatencySummary(
        count=len(e2e_values),
        p50_ms=e2e_p50,
        p95_ms=e2e_p95,
        budget_ms=e2e_budget_ms,
        inclusive=False,
        passed=_check_budget(e2e_p95, e2e_budget_ms, inclusive=False),
    )

    total_records = len(records)
    tool_correct = sum(1 for r in records if r.predicted_tool == r.expected_tool)
    slot_correct = 0
    slot_total = 0
    exact_correct = 0
    for record in records:
        matched, total = _score_slots(record)
        slot_correct += matched
        slot_total += total
        if _is_exact_match(record):
            exact_correct += 1

    tool_accuracy = tool_correct / total_records
    slot_accuracy = (slot_correct / slot_total) if slot_total > 0 else 1.0
    exact_accuracy = exact_correct / total_records
    peak_ram_max_mb = max(r.peak_ram_mb for r in records)

    lang_buckets: dict[str, list[BenchmarkRecord]] = {}
    for record in records:
        if record.language is not None:
            lang_buckets.setdefault(record.language, []).append(record)

    by_language: list[LanguageSummary] = []
    for language in sorted(lang_buckets):
        items = lang_buckets[language]
        lang_slot_correct = 0
        lang_slot_total = 0
        for item in items:
            matched, total = _score_slots(item)
            lang_slot_correct += matched
            lang_slot_total += total
        lang_e2e = [item.total_ms for item in items]
        by_language.append(
            LanguageSummary(
                language=language,
                count=len(items),
                tool_correct=sum(
                    1 for item in items if item.predicted_tool == item.expected_tool
                ),
                slot_correct=lang_slot_correct,
                slot_total=lang_slot_total,
                exact_correct=sum(1 for item in items if _is_exact_match(item)),
                e2e_p50_ms=percentile(lang_e2e, 50.0),
                e2e_p95_ms=percentile(lang_e2e, 95.0),
            )
        )

    return BenchmarkReport(
        total_records=total_records,
        stt=stt_summary,
        llm=llm_summary,
        e2e=e2e_summary,
        peak_ram_max_mb=peak_ram_max_mb,
        tool_correct=tool_correct,
        tool_accuracy=tool_accuracy,
        slot_correct=slot_correct,
        slot_total=slot_total,
        slot_accuracy=slot_accuracy,
        exact_correct=exact_correct,
        exact_accuracy=exact_accuracy,
        all_budgets_passed=(
            stt_summary.passed and llm_summary.passed and e2e_summary.passed
        ),
        by_language=tuple(by_language),
    )


def _format_budget(summary: LatencySummary) -> str:
    op = "<=" if summary.inclusive else "<"
    return f"{op} {summary.budget_ms:.0f} ms"


def _status_badge(passed: bool) -> str:
    return "PASS" if passed else "FAIL"


def render_markdown_report(report: BenchmarkReport) -> str:
    """Format a BenchmarkReport as GitHub-flavored Markdown tables."""
    lines = [
        "## Phase 1 Benchmark Report",
        "",
        f"- **Samples:** {report.total_records}",
        f"- **Peak RAM (max):** {report.peak_ram_max_mb:.1f} MB",
        f"- **Overall Latency Verdict:** {_status_badge(report.all_budgets_passed)}",
        "",
        "### Latency Summary",
        "",
        "| Metric | N | p50 (ms) | p95 (ms) | Budget (p95) | Status |",
        "| --- | ---: | ---: | ---: | ---: | :---: |",
        (
            f"| STT | {report.stt.count} | {report.stt.p50_ms:.1f} | "
            f"{report.stt.p95_ms:.1f} | {_format_budget(report.stt)} | "
            f"{_status_badge(report.stt.passed)} |"
        ),
        (
            f"| LLM | {report.llm.count} | {report.llm.p50_ms:.1f} | "
            f"{report.llm.p95_ms:.1f} | {_format_budget(report.llm)} | "
            f"{_status_badge(report.llm.passed)} |"
        ),
        (
            f"| E2E | {report.e2e.count} | {report.e2e.p50_ms:.1f} | "
            f"{report.e2e.p95_ms:.1f} | {_format_budget(report.e2e)} | "
            f"{_status_badge(report.e2e.passed)} |"
        ),
        "",
        "### Accuracy Summary",
        "",
        "| Metric | Correct / Total | Accuracy |",
        "| --- | ---: | ---: |",
        (
            f"| Tool Accuracy | {report.tool_correct} / {report.total_records} | "
            f"{report.tool_accuracy * 100.0:.1f}% |"
        ),
        (
            f"| Slot Accuracy | {report.slot_correct} / {report.slot_total} | "
            f"{report.slot_accuracy * 100.0:.1f}% |"
        ),
        (
            f"| Exact Match (Tool + Args) | "
            f"{report.exact_correct} / {report.total_records} | "
            f"{report.exact_accuracy * 100.0:.1f}% |"
        ),
    ]

    if report.by_language:
        lines.extend(
            [
                "",
                "### Breakdown by Language",
                "",
                (
                    "| Language | N | Tool Acc | Slot Acc | Exact Match | "
                    "E2E p50 (ms) | E2E p95 (ms) |"
                ),
                "| --- | ---: | ---: | ---: | ---: | ---: | ---: |",
            ]
        )
        for item in report.by_language:
            tool_pct = (item.tool_correct / item.count) * 100.0
            slot_pct = (
                (item.slot_correct / item.slot_total) * 100.0
                if item.slot_total > 0
                else 100.0
            )
            exact_pct = (item.exact_correct / item.count) * 100.0
            lines.append(
                f"| {item.language} | {item.count} | {tool_pct:.1f}% | "
                f"{slot_pct:.1f}% | {exact_pct:.1f}% | "
                f"{item.e2e_p50_ms:.1f} | {item.e2e_p95_ms:.1f} |"
            )

    return "\n".join(lines) + "\n"


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Score Phase 1 hardware benchmark JSONL output."
    )
    parser.add_argument(
        "results_jsonl",
        type=Path,
        help="Path to the benchmark JSONL output file.",
    )
    parser.add_argument(
        "--stt-budget-ms",
        type=float,
        default=DEFAULT_STT_BUDGET_MS,
        help=f"STT p95 budget in ms (inclusive, default: {DEFAULT_STT_BUDGET_MS:.0f}).",
    )
    parser.add_argument(
        "--llm-budget-ms",
        type=float,
        default=DEFAULT_LLM_BUDGET_MS,
        help=f"LLM p95 budget in ms (inclusive, default: {DEFAULT_LLM_BUDGET_MS:.0f}).",
    )
    parser.add_argument(
        "--e2e-budget-ms",
        type=float,
        default=DEFAULT_E2E_BUDGET_MS,
        help=f"E2E p95 budget in ms (strict <, default: {DEFAULT_E2E_BUDGET_MS:.0f}).",
    )
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=None,
        help="Optional path to also write the Markdown report.",
    )
    parser.add_argument(
        "--fail-on-budget",
        action="store_true",
        help="Exit with code 1 if any latency budget fails.",
    )
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """CLI entrypoint."""
    args = _build_parser().parse_args(argv)
    try:
        records = load_results_jsonl(args.results_jsonl)
        report = score_records(
            records,
            stt_budget_ms=args.stt_budget_ms,
            llm_budget_ms=args.llm_budget_ms,
            e2e_budget_ms=args.e2e_budget_ms,
        )
    except (OSError, ValueError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2

    markdown = render_markdown_report(report)
    print(markdown, end="")
    if args.output is not None:
        args.output.write_text(markdown, encoding="utf-8")

    if args.fail_on_budget and not report.all_budgets_passed:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
