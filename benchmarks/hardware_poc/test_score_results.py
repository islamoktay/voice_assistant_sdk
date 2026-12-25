"""Unit tests for the Phase 1 benchmark corpus and scoring harness."""

from __future__ import annotations

import io
import json
import sys
import tempfile
import unicodedata
import unittest
from contextlib import redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import score_results  # noqa: E402


def _write_jsonl(rows: list[dict[str, object]], directory: Path) -> Path:
    path = directory / "results.jsonl"
    content = "\n".join(json.dumps(row, ensure_ascii=False) for row in rows) + "\n"
    path.write_text(content, encoding="utf-8")
    return path


class CorpusValidationTests(unittest.TestCase):
    def test_corpus_v1_structure_and_coverage(self) -> None:
        corpus_path = HERE / "corpus_v1.json"
        data = json.loads(corpus_path.read_text(encoding="utf-8"))
        self.assertIsInstance(data, list)
        self.assertEqual(len(data), 30)

        lang_counts: dict[str, int] = {}
        ids: set[str] = set()
        transcripts: list[str] = []
        multi_seat_count = 0
        reject_count = 0
        short_clip_count = 0

        for entry in data:
            for key in (
                "id",
                "language",
                "category",
                "short_clip",
                "approx_duration_s",
                "transcript",
                "screen_id",
                "expected_tool",
                "expected_args",
            ):
                self.assertIn(key, entry)

            self.assertNotIn(entry["id"], ids)
            ids.add(entry["id"])
            lang_counts[entry["language"]] = lang_counts.get(entry["language"], 0) + 1
            transcripts.append(entry["transcript"])

            if entry["short_clip"]:
                short_clip_count += 1
                self.assertLessEqual(entry["approx_duration_s"], 2.0)

            if entry["expected_tool"] == "reject_action":
                reject_count += 1
                self.assertEqual(entry["expected_args"], {})

            if entry["expected_tool"] == "create_order":
                orders = entry["expected_args"].get("orders", [])
                if len(orders) >= 2:
                    multi_seat_count += 1

        self.assertEqual(
            lang_counts,
            {"tr": 10, "en": 10, "code_switched": 10},
        )
        self.assertGreaterEqual(short_clip_count, 6)
        self.assertGreaterEqual(multi_seat_count, 3)
        self.assertGreaterEqual(reject_count, 3)

        joined_transcripts = " ".join(transcripts)
        for token in ("14A", "22F", "18C"):
            self.assertIn(token, joined_transcripts)

        all_locations = {
            entry["expected_args"].get("location")
            for entry in data
            if entry["expected_tool"] == "fill_form_field"
        }
        self.assertIn("GALLEY_FWD", all_locations)
        self.assertIn("LAV_2L", all_locations)


class ScoreResultsTests(unittest.TestCase):
    def test_passing_synthetic_jsonl_and_markdown_output(self) -> None:
        rows: list[dict[str, object]] = [
            {
                "id": "tr_01",
                "language": "tr",
                "stt_ms": 800,
                "llm_ms": 0,
                "total_ms": 900,
                "expected_tool": "navigate",
                "predicted_tool": "navigate",
                "expected_args": {"target": "inventory"},
                "predicted_args": {"target": "inventory"},
                "peak_ram_mb": 420.5,
            },
            {
                "id": "en_01",
                "language": "en",
                "stt_ms": 1100,
                "llm_ms": 350,
                "total_ms": 1600,
                "expected_tool": "create_order",
                "predicted_tool": "create_order",
                "expected_args": {
                    "orders": [
                        {
                            "seat": "14A",
                            "items": [{"item_name": "coffee", "quantity": 1}],
                        }
                    ]
                },
                "predicted_args": {
                    "orders": [
                        {
                            "seat": "14a",
                            "items": [{"item_name": "Coffee", "quantity": 1}],
                        }
                    ]
                },
                "peak_ram_mb": 512.0,
            },
            {
                "id": "cs_01",
                "language": "code_switched",
                "stt_ms": 1200,
                "llm_ms": 500,
                "total_ms": 1950,
                "expected_tool": "reject_action",
                "predicted_tool": "reject_action",
                "expected_args": {},
                "predicted_args": {},
                "peak_ram_mb": 490.0,
            },
        ]

        with tempfile.TemporaryDirectory() as tmp:
            path = _write_jsonl(rows, Path(tmp))
            out_path = Path(tmp) / "report.md"

            buf = io.StringIO()
            with redirect_stdout(buf):
                code = score_results.main(
                    [str(path), "--output", str(out_path), "--fail-on-budget"]
                )

            self.assertEqual(code, 0)
            output = buf.getvalue()
            self.assertEqual(output, out_path.read_text(encoding="utf-8"))
            self.assertIn("| STT | 3 | 1100.0 | 1190.0 | <= 1500 ms | PASS |", output)
            self.assertIn("| LLM | 3 | 350.0 | 485.0 | <= 600 ms | PASS |", output)
            self.assertIn("| E2E | 3 | 1600.0 | 1915.0 | < 2500 ms | PASS |", output)
            self.assertIn("| Tool Accuracy | 3 / 3 | 100.0% |", output)
            self.assertIn("| Slot Accuracy | 2 / 2 | 100.0% |", output)
            self.assertIn("| Exact Match (Tool + Args) | 3 / 3 | 100.0% |", output)
            self.assertIn("### Breakdown by Language", output)
            self.assertIn("512.0 MB", output)

    def test_budget_boundary_conditions(self) -> None:
        # Exact boundary: STT == 1500 PASS, LLM == 600 PASS, E2E == 2500 FAIL (< 2500)
        exact_boundary = [
            score_results.BenchmarkRecord(
                stt_ms=1500.0,
                llm_ms=600.0,
                total_ms=2500.0,
                expected_tool="navigate",
                predicted_tool="navigate",
                expected_args={"target": "inventory"},
                predicted_args={"target": "inventory"},
                peak_ram_mb=400.0,
            )
        ]
        report = score_results.score_records(exact_boundary)
        self.assertTrue(report.stt.passed)
        self.assertTrue(report.llm.passed)
        self.assertFalse(report.e2e.passed)
        self.assertFalse(report.all_budgets_passed)

        # Strict pass at 2499.9 ms
        just_under = [
            score_results.BenchmarkRecord(
                stt_ms=1500.0,
                llm_ms=600.0,
                total_ms=2499.9,
                expected_tool="navigate",
                predicted_tool="navigate",
                expected_args={"target": "inventory"},
                predicted_args={"target": "inventory"},
                peak_ram_mb=400.0,
            )
        ]
        self.assertTrue(score_results.score_records(just_under).all_budgets_passed)

    def test_fail_on_budget_exit_code(self) -> None:
        rows: list[dict[str, object]] = [
            {
                "stt_ms": 1600,
                "llm_ms": 700,
                "total_ms": 2600,
                "expected_tool": "navigate",
                "predicted_tool": "navigate",
                "expected_args": {"target": "inventory"},
                "predicted_args": {"target": "inventory"},
                "peak_ram_mb": 600,
            }
        ]
        with tempfile.TemporaryDirectory() as tmp:
            path = _write_jsonl(rows, Path(tmp))
            buf = io.StringIO()
            with redirect_stdout(buf):
                code = score_results.main([str(path), "--fail-on-budget"])
            self.assertEqual(code, 1)
            self.assertIn("Overall Latency Verdict:** FAIL", buf.getvalue())

    def test_accuracy_partial_matches_extra_keys_and_bool_int(self) -> None:
        records = [
            # Wrong tool: counts as 0 tool, 0/2 slots, 0 exact
            score_results.BenchmarkRecord(
                stt_ms=500.0,
                llm_ms=200.0,
                total_ms=900.0,
                expected_tool="adjust_stock",
                predicted_tool="navigate",
                expected_args={"item_name": "water", "delta": 2},
                predicted_args={"item_name": "water", "delta": 2},
                peak_ram_mb=300.0,
            ),
            # Right tool, 1/2 slots match (bool True != int 1)
            score_results.BenchmarkRecord(
                stt_ms=500.0,
                llm_ms=200.0,
                total_ms=900.0,
                expected_tool="adjust_stock",
                predicted_tool="adjust_stock",
                expected_args={"item_name": "water", "delta": 1},
                predicted_args={"item_name": "water", "delta": True},
                peak_ram_mb=300.0,
            ),
            # Right tool, all expected slots match, but extra arg fails exact match
            score_results.BenchmarkRecord(
                stt_ms=500.0,
                llm_ms=None,
                total_ms=650.0,
                expected_tool="navigate",
                predicted_tool="navigate",
                expected_args={"target": "inventory"},
                predicted_args={"target": "inventory", "extra": "ignored"},
                peak_ram_mb=300.0,
            ),
        ]
        report = score_results.score_records(records)
        self.assertEqual(report.llm.count, 2)
        self.assertEqual(report.tool_correct, 2)
        self.assertEqual(report.slot_correct, 2)
        self.assertEqual(report.slot_total, 5)
        self.assertEqual(report.exact_correct, 0)

    def test_turkish_unicode_normalization(self) -> None:
        nfc = unicodedata.normalize("NFC", "İSTANBUL çay  14A’ya")
        nfd = unicodedata.normalize("NFD", "istanbul ÇAY 14a'ya")
        self.assertTrue(score_results.values_equal(nfc, nfd))
        self.assertTrue(score_results.values_equal("IŞIK", "ışık"))
        self.assertTrue(score_results.values_equal("INVENTORY", "inventory"))

    def test_validation_errors(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            empty = Path(tmp) / "empty.jsonl"
            empty.write_text("\n  \n", encoding="utf-8")
            with self.assertRaises(ValueError):
                score_results.load_results_jsonl(empty)

            bad_json = Path(tmp) / "bad.jsonl"
            bad_json.write_text("{not-json}\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                score_results.load_results_jsonl(bad_json)

            missing = _write_jsonl([{"stt_ms": 100}], Path(tmp))
            with self.assertRaises(ValueError):
                score_results.load_results_jsonl(missing)

            bad_type = _write_jsonl(
                [
                    {
                        "stt_ms": True,
                        "llm_ms": 100,
                        "total_ms": 200,
                        "expected_tool": "navigate",
                        "predicted_tool": "navigate",
                        "expected_args": {},
                        "predicted_args": {},
                        "peak_ram_mb": 300,
                    }
                ],
                Path(tmp),
            )
            with self.assertRaises(ValueError):
                score_results.load_results_jsonl(bad_type)

    def test_percentile_single_and_interpolation(self) -> None:
        self.assertEqual(score_results.percentile([42.0], 95.0), 42.0)
        self.assertAlmostEqual(
            score_results.percentile([10.0, 20.0, 30.0, 40.0], 50.0), 25.0
        )
        self.assertAlmostEqual(
            score_results.percentile([10.0, 20.0, 30.0, 40.0], 95.0), 38.5
        )


if __name__ == "__main__":
    unittest.main()
