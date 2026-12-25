"""Unit tests for the bilingual synthetic dataset, LoRA config, and GGUF eval."""

from __future__ import annotations

import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import eval_gguf  # noqa: E402
import generate_dataset  # noqa: E402
import train_lora  # noqa: E402


class GenerateDatasetTests(unittest.TestCase):
    def test_generates_1200_balanced_thinking_disabled_examples(self) -> None:
        records = generate_dataset.generate_samples(total=1200, seed=7, noise_rate=0.5)
        self.assertEqual(len(records), 1200)

        lang_counts: dict[str, int] = {}
        noise_types: set[str] = set()
        categories: set[str] = set()

        for rec in records:
            lang = rec["language"]
            lang_counts[lang] = lang_counts.get(lang, 0) + 1
            categories.add(rec["category"])
            noise_types.update(rec["noise_applied"])

            text: str = rec["text"]
            self.assertIn("<|im_start|>system\n", text)
            self.assertIn("<|im_start|>user\n", text)
            self.assertIn("<|im_start|>assistant\n<think>\n\n</think>\n", text)
            self.assertTrue(text.endswith("<|im_end|>\n"))

            after_think = text.split(generate_dataset.EMPTY_THINK_PREFILL, 1)[1]
            json_part = after_think.split("<|im_end|>", 1)[0]
            self.assertEqual(json_part, rec["completion"])
            # Compact JSON has no space after ":" or "," separating keys.
            parsed = json.loads(json_part)
            self.assertEqual(set(parsed.keys()), {"tool", "args"})
            self.assertNotIn("<think>", json_part)
            self.assertNotIn("</think>", json_part)
            self.assertEqual(parsed["tool"], rec["expected_tool"])
            self.assertEqual(parsed["args"], rec["expected_args"])

            errors = generate_dataset.validate_tool_call(
                rec["screen_id"], parsed["tool"], parsed["args"]
            )
            self.assertEqual(errors, [], f"Invalid sample {rec['id']}: {errors}")

        self.assertEqual(lang_counts, {"tr": 480, "en": 480, "code_switched": 240})
        self.assertEqual(
            categories,
            {"navigation", "stock", "order", "form_field", "out_of_domain"},
        )
        self.assertIn("filler_word", noise_types)
        self.assertIn("dropped_suffix", noise_types)
        self.assertIn("phonetic_typo", noise_types)

    def test_reproducible_seed_and_cli_val_split(self) -> None:
        a = generate_dataset.generate_samples(total=100, seed=123)
        b = generate_dataset.generate_samples(total=100, seed=123)
        self.assertEqual(a, b)

        with tempfile.TemporaryDirectory() as tmp:
            train_path = Path(tmp) / "train.jsonl"
            val_path = Path(tmp) / "val.jsonl"
            buf = io.StringIO()
            with redirect_stdout(buf):
                code = generate_dataset.main(
                    [
                        "--total",
                        "100",
                        "--output",
                        str(train_path),
                        "--val-output",
                        str(val_path),
                        "--val-ratio",
                        "0.1",
                        "--seed",
                        "9",
                    ]
                )
            self.assertEqual(code, 0)
            train_lines = train_path.read_text(encoding="utf-8").strip().splitlines()
            val_lines = val_path.read_text(encoding="utf-8").strip().splitlines()
            self.assertEqual(len(train_lines), 90)
            self.assertEqual(len(val_lines), 10)

    def test_noise_preserves_seat_and_location_codes(self) -> None:
        records = generate_dataset.generate_samples(total=200, seed=99, noise_rate=1.0)
        for rec in records:
            if rec["expected_tool"] == "fill_form_field":
                loc = rec["expected_args"]["location"]
                self.assertIn(loc, generate_dataset.CABIN_LOCATIONS)
            if rec["expected_tool"] == "create_order":
                for order in rec["expected_args"]["orders"]:
                    self.assertRegex(order["seat"], r"^[1-9][0-9]?[A-F]$")

    def test_validation_rejects_bad_ratios_and_schemas(self) -> None:
        with self.assertRaises(ValueError):
            generate_dataset.generate_samples(
                total=10, tr_ratio=0.5, en_ratio=0.5, cs_ratio=0.5
            )
        self.assertTrue(
            generate_dataset.validate_tool_call(
                "order", "create_order", {"orders": [{"seat": "99Z", "items": []}]}
            )
        )
        self.assertTrue(
            generate_dataset.validate_tool_call("home", "create_order", {"orders": []})
        )


class TrainLoraConfigTests(unittest.TestCase):
    def test_dry_run_defaults_and_rank_8_with_merge(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            data_path = Path(tmp) / "train.jsonl"
            records = generate_dataset.generate_samples(total=20, seed=5)
            generate_dataset.write_jsonl(records, data_path)

            buf = io.StringIO()
            with redirect_stdout(buf):
                code = train_lora.main(
                    ["--train-file", str(data_path), "--dry-run"]
                )
            self.assertEqual(code, 0)
            payload = json.loads(buf.getvalue())
            self.assertEqual(payload["config"]["rank"], 16)
            self.assertEqual(payload["config"]["alpha"], 32)
            self.assertEqual(payload["config"]["target_modules"], ["q_proj", "v_proj"])
            self.assertFalse(payload["config"]["merge"])
            self.assertEqual(payload["dataset"]["total_rows"], 20)
            self.assertEqual(payload["dataset"]["thinking_disabled_rows"], 20)

            buf2 = io.StringIO()
            with redirect_stdout(buf2):
                code2 = train_lora.main(
                    [
                        "--train-file",
                        str(data_path),
                        "--rank",
                        "8",
                        "--merge",
                        "--dry-run",
                    ]
                )
            self.assertEqual(code2, 0)
            payload2 = json.loads(buf2.getvalue())
            self.assertEqual(payload2["config"]["rank"], 8)
            self.assertTrue(payload2["config"]["merge"])

    def test_rejects_missing_empty_think_prefill(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp) / "bad.jsonl"
            bad.write_text(
                json.dumps({"text": "<|im_start|>assistant\n{\"tool\":\"reject_action\",\"args\":{}}<|im_end|>"})
                + "\n",
                encoding="utf-8",
            )
            with self.assertRaises(ValueError):
                train_lora.validate_dataset_jsonl(bad)

    def test_rejects_unsupported_rank(self) -> None:
        with self.assertRaises(SystemExit) as ctx:
            train_lora.main(["--rank", "32", "--dry-run"])
        self.assertEqual(ctx.exception.code, 2)


class EvalGgufTests(unittest.TestCase):
    def test_perfect_predictions_against_corpus_v1(self) -> None:
        corpus = eval_gguf.load_corpus()
        self.assertEqual(len(corpus), 30)

        with tempfile.TemporaryDirectory() as tmp:
            preds_path = Path(tmp) / "preds.jsonl"
            with preds_path.open("w", encoding="utf-8") as handle:
                for item in corpus:
                    raw = json.dumps(
                        {
                            "tool": item["expected_tool"],
                            "args": item["expected_args"],
                        },
                        ensure_ascii=False,
                        separators=(",", ":"),
                    )
                    handle.write(
                        json.dumps(
                            {"id": item["id"], "raw_output": raw, "llm_ms": 250.0},
                            ensure_ascii=False,
                        )
                        + "\n"
                    )

            out_md = Path(tmp) / "eval.md"
            buf = io.StringIO()
            with redirect_stdout(buf):
                code = eval_gguf.main(
                    [
                        "--predictions",
                        str(preds_path),
                        "--output",
                        str(out_md),
                        "--fail-under-json",
                        "1.0",
                        "--fail-under-tool",
                        "1.0",
                        "--fail-under-slot",
                        "1.0",
                    ]
                )
            self.assertEqual(code, 0)
            output = buf.getvalue()
            self.assertIn("| Strict JSON Conformance | 30 / 30 | 100.0% |", output)
            self.assertIn("| Tool Accuracy | 30 / 30 | 100.0% |", output)
            self.assertIn("| Exact Match (Tool + Args) | 30 / 30 | 100.0% |", output)
            self.assertTrue(out_md.exists())

    def test_detects_malformed_json_schema_error_and_think_leak(self) -> None:
        corpus = eval_gguf.load_corpus()
        item = corpus[0]

        bad_json = eval_gguf.evaluate_raw_prediction(item, "{broken")
        self.assertFalse(bad_json.json_valid)
        self.assertFalse(bad_json.exact_match)

        leaked = eval_gguf.evaluate_raw_prediction(
            item,
            '<think>reasoning</think>\n{"tool":"navigate","args":{"target":"inventory"}}',
        )
        self.assertTrue(leaked.think_leak)
        self.assertFalse(leaked.exact_match)

        empty_stripped = eval_gguf.evaluate_raw_prediction(
            item,
            '<think>\n\n</think>\n{"tool":"navigate","args":{"target":"inventory"}}',
            strip_empty_think=True,
        )
        self.assertFalse(empty_stripped.think_leak)
        self.assertTrue(empty_stripped.exact_match)

        bad_schema = eval_gguf.evaluate_raw_prediction(
            item, '{"tool":"create_order","args":{"orders":[]}}'
        )
        self.assertTrue(bad_schema.json_valid)
        self.assertFalse(bad_schema.schema_valid)

        with tempfile.TemporaryDirectory() as tmp:
            preds_path = Path(tmp) / "partial.jsonl"
            preds_path.write_text(
                json.dumps({"id": item["id"], "raw_output": "{bad"}) + "\n",
                encoding="utf-8",
            )
            buf = io.StringIO()
            with redirect_stdout(buf):
                code = eval_gguf.main(
                    ["--predictions", str(preds_path), "--fail-under-json", "0.9"]
                )
            self.assertEqual(code, 1)


if __name__ == "__main__":
    unittest.main()
