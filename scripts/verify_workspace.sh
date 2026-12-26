#!/usr/bin/env bash
set -euo pipefail

# Local workspace verification for voice_assistant_sdk.
# Enforces package boundary rules, git binary exclusions, formatting,
# strict static analysis, Dart/Flutter test suites, and Python ML/benchmark tests.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

step() {
  printf '\n==> %s\n' "$1"
}

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

step "1/7 Checking package boundaries and forbidden git artifacts"

# Verify zero model weights or native binaries are tracked in git.
tracked_binaries="$(
  git ls-files \
    '*.gguf' \
    '*.onnx' \
    '*.bin' \
    '*.so' \
    '*.dylib' \
    '*.dll' \
    '*.a' \
    '*.xcframework' \
    '*.xcframework/*'
)"
if [[ -n "${tracked_binaries}" ]]; then
  printf '%s\n' "${tracked_binaries}" >&2
  fail "Forbidden model weights or native binary artifacts are tracked in git."
fi
echo "OK: No model weights or native binaries tracked in git."

# Enforce Dart package boundary invariants (comment lines stripped so doc
# examples referencing illustrative identifiers do not trigger false positives).
python3 - <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(".")

airline_tokens = [
    "GALLEY_FWD",
    "LAV_2L",
    "DOOR_1R",
    "adjust_stock",
    "create_order",
    "ManifestPiiRedactor",
    "AirlineActionValidator",
    "SKU_WATER_500ML",
]

flutter_imports = [
    r"\bpackage:flutter/",
    r"\bdart:ui\b",
]

state_mgmt_imports = [
    r"\bpackage:(flutter_)?bloc/",
    r"\bpackage:(flutter_|hooks_)?riverpod/",
]

state_mgmt_deps = re.compile(
    r"^\s*(bloc|flutter_bloc|riverpod|flutter_riverpod|hooks_riverpod)\s*:",
    re.MULTILINE,
)

flutter_dep = re.compile(r"^\s*flutter\s*:", re.MULTILINE)


def strip_comment_lines(text: str) -> str:
    return "\n".join(
        line for line in text.splitlines() if not line.lstrip().startswith("//")
    )


errors: list[str] = []


def check_package(
    pkg_dir: pathlib.Path,
    forbid_flutter_dep: bool,
    forbid_flutter_imports: bool,
    forbid_state_mgmt: bool,
    forbid_airline: bool,
) -> None:
    pubspec = pkg_dir / "pubspec.yaml"
    if not pubspec.is_file():
        errors.append(f"Missing {pubspec}")
        return

    pubspec_text = pubspec.read_text(encoding="utf-8")
    if forbid_flutter_dep and flutter_dep.search(pubspec_text):
        errors.append(f"{pubspec}: forbidden Flutter dependency")
    if forbid_state_mgmt and state_mgmt_deps.search(pubspec_text):
        errors.append(f"{pubspec}: forbidden BLoC/Riverpod dependency")

    lib_dir = pkg_dir / "lib"
    if not lib_dir.is_dir():
        errors.append(f"Missing {lib_dir}")
        return

    for dart_file in sorted(lib_dir.rglob("*.dart")):
        code = strip_comment_lines(dart_file.read_text(encoding="utf-8"))
        if forbid_flutter_imports:
            for pat in flutter_imports:
                if re.search(pat, code):
                    errors.append(f"{dart_file}: forbidden Flutter import ({pat})")
        if forbid_state_mgmt:
            for pat in state_mgmt_imports:
                if re.search(pat, code):
                    errors.append(
                        f"{dart_file}: forbidden BLoC/Riverpod import ({pat})"
                    )
        if forbid_airline:
            for token in airline_tokens:
                if token in code:
                    errors.append(f"{dart_file}: forbidden airline token ({token})")


check_package(
    root / "packages/voice_assistant_core",
    forbid_flutter_dep=True,
    forbid_flutter_imports=True,
    forbid_state_mgmt=True,
    forbid_airline=True,
)
check_package(
    root / "packages/voice_assistant_flutter",
    forbid_flutter_dep=False,
    forbid_flutter_imports=False,
    forbid_state_mgmt=True,
    forbid_airline=True,
)
check_package(
    root / "packages/voice_assistant_native",
    forbid_flutter_dep=False,
    forbid_flutter_imports=True,
    forbid_state_mgmt=True,
    forbid_airline=True,
)
check_package(
    root / "packages/voice_assistant_sqlcipher",
    forbid_flutter_dep=False,
    forbid_flutter_imports=False,
    forbid_state_mgmt=True,
    forbid_airline=True,
)

if errors:
    for err in errors:
        print(f"BOUNDARY ERROR: {err}", file=sys.stderr)
    sys.exit(1)

print("OK: Package boundaries verified (core, flutter, native, sqlcipher).")
PY

step "2/7 Resolving workspace dependencies (flutter pub get)"
flutter pub get

step "3/7 Checking Dart formatting"
dart format --output=none --set-exit-if-changed packages/

step "4/7 Running strict static analysis"
dart analyze --fatal-infos packages/

step "5/7 Running Dart & Flutter package and example tests"
(cd packages/voice_assistant_core && dart test)
(cd packages/voice_assistant_flutter && flutter test)
(cd packages/voice_assistant_native && flutter test)
(cd packages/voice_assistant_sqlcipher && flutter test)
(cd examples/airline_crew_demo && flutter pub get && dart analyze --fatal-infos && flutter test)

step "6/7 Running Python benchmark & ML pipeline checks"
python3 -m unittest benchmarks/hardware_poc/test_score_results.py
python3 -c "import json; d=json.load(open('benchmarks/hardware_poc/corpus_v1.json')); assert len(d)==30, f'Expected 30 corpus entries, got {len(d)}'"
python3 -m unittest ml/lora_pipeline/test_generate_dataset.py
python3 -m py_compile \
  ml/lora_pipeline/generate_dataset.py \
  ml/lora_pipeline/train_lora.py \
  ml/lora_pipeline/eval_gguf.py

step "7/7 Running shell syntax and native C helper checks"
bash -n scripts/build_native_libs.sh scripts/fetch_models.sh scripts/verify_workspace.sh
cmp -s \
  packages/voice_assistant_native/src/page_size_check.c \
  packages/voice_assistant_native/ios/Classes/page_size_check.c \
  || fail "page_size_check.c in src/ and ios/Classes/ have drifted out of sync."
echo "OK: Shell scripts valid and page_size_check.c copies match."

if command -v cc >/dev/null 2>&1; then
  tmp_obj="$(mktemp /tmp/va_page_size_check.XXXXXX.o)"
  trap 'rm -f "${tmp_obj}"' EXIT
  cc -std=c11 -Wall -Wextra -Werror -c \
    packages/voice_assistant_native/src/page_size_check.c \
    -o "${tmp_obj}"
  rm -f "${tmp_obj}"
  trap - EXIT
  echo "OK: page_size_check.c compiled cleanly with -Wall -Wextra -Werror."
else
  echo "SKIP: cc not installed; skipping page_size_check.c compile check."
fi

printf '\nAll workspace checks passed.\n'
