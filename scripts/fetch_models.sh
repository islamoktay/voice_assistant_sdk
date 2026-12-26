#!/usr/bin/env bash
set -euo pipefail

# Downloads open-source model weights outside git for zero-MDM self-contained
# Flutter app builds (used with AssetBundleModelProvider).

TARGET_DIR="./assets/models"
WHISPER_VARIANT="base"
FORCE=0

usage() {
  cat <<'EOF'
Usage: ./scripts/fetch_models.sh [--dir <target_dir>] [--whisper base|tiny] [--force]

Downloads stock offline models into <target_dir> (default: ./assets/models):
  - qwen3-0.6b-q4_k_m.gguf   (Qwen3 0.6B Q4_K_M, Unsloth GGUF)
  - ggml-base.bin / ggml-tiny.bin (Whisper multilingual, ggerganov/whisper.cpp)
  - ggml-silero-v5.1.2.bin   (Silero VAD v5.1.2, ggml-org/whisper-vad)

Options:
  --dir <path>            Destination directory (default: ./assets/models)
  --whisper <base|tiny>   Whisper model size (default: base)
  --force                 Re-download even if non-empty files already exist
  -h, --help              Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dir)
      TARGET_DIR="${2:-}"
      shift 2
      ;;
    --whisper)
      WHISPER_VARIANT="${2:-}"
      shift 2
      ;;
    --force)
      FORCE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "${TARGET_DIR}" ]]; then
  echo "ERROR: --dir must not be empty." >&2
  exit 1
fi

case "${WHISPER_VARIANT}" in
  base)
    WHISPER_FILE="ggml-base.bin"
    ;;
  tiny)
    WHISPER_FILE="ggml-tiny.bin"
    ;;
  *)
    echo "ERROR: Invalid --whisper value '${WHISPER_VARIANT}' (expected base or tiny)." >&2
    exit 1
    ;;
esac

mkdir -p "${TARGET_DIR}"

sha256_file() {
  local file="$1"
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${file}" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${file}" | awk '{print $1}'
  else
    echo "UNKNOWN"
  fi
}

size_bytes() {
  wc -c < "$1" | tr -d ' '
}

download() {
  local name="$1"
  local url="$2"
  local dest="${TARGET_DIR}/${name}"

  if [[ "${FORCE}" -eq 0 && -s "${dest}" ]]; then
    echo "SKIP: ${dest} already exists ($(size_bytes "${dest}") bytes)."
    return
  fi

  echo "DOWNLOAD: ${name} -> ${dest}"
  curl -fL --progress-bar -o "${dest}.tmp" "${url}"
  mv "${dest}.tmp" "${dest}"
}

download "qwen3-0.6b-q4_k_m.gguf" \
  "https://huggingface.co/unsloth/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q4_K_M.gguf"
download "${WHISPER_FILE}" \
  "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${WHISPER_FILE}"
download "ggml-silero-v5.1.2.bin" \
  "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin"

LLM_SHA="$(sha256_file "${TARGET_DIR}/qwen3-0.6b-q4_k_m.gguf")"
LLM_SIZE="$(size_bytes "${TARGET_DIR}/qwen3-0.6b-q4_k_m.gguf")"
STT_SHA="$(sha256_file "${TARGET_DIR}/${WHISPER_FILE}")"
STT_SIZE="$(size_bytes "${TARGET_DIR}/${WHISPER_FILE}")"
VAD_SHA="$(sha256_file "${TARGET_DIR}/ggml-silero-v5.1.2.bin")"
VAD_SIZE="$(size_bytes "${TARGET_DIR}/ggml-silero-v5.1.2.bin")"

cat <<EOF

Downloaded model artifacts:
  - ${TARGET_DIR}/qwen3-0.6b-q4_k_m.gguf (${LLM_SIZE} bytes, sha256=${LLM_SHA})
  - ${TARGET_DIR}/${WHISPER_FILE} (${STT_SIZE} bytes, sha256=${STT_SHA})
  - ${TARGET_DIR}/ggml-silero-v5.1.2.bin (${VAD_SIZE} bytes, sha256=${VAD_SHA})

Add to your host app pubspec.yaml (and add assets/models/ to .gitignore):
flutter:
  assets:
    - assets/models/qwen3-0.6b-q4_k_m.gguf
    - assets/models/${WHISPER_FILE}
    - assets/models/ggml-silero-v5.1.2.bin

Paste into AssetModelBundleSpec:
const AssetModelBundleSpec(
  bundleVersion: 'v1.0.0',
  stt: AssetModelSpec(
    assetKey: 'assets/models/${WHISPER_FILE}',
    fileName: '${WHISPER_FILE}',
    expectedSha256: '${STT_SHA}',
    expectedSizeBytes: ${STT_SIZE},
  ),
  llm: AssetModelSpec(
    assetKey: 'assets/models/qwen3-0.6b-q4_k_m.gguf',
    fileName: 'qwen3-0.6b-q4_k_m.gguf',
    expectedSha256: '${LLM_SHA}',
    expectedSizeBytes: ${LLM_SIZE},
  ),
  vad: AssetModelSpec(
    assetKey: 'assets/models/ggml-silero-v5.1.2.bin',
    fileName: 'ggml-silero-v5.1.2.bin',
    expectedSha256: '${VAD_SHA}',
    expectedSizeBytes: ${VAD_SIZE},
  ),
)
EOF
