#!/usr/bin/env bash
set -euo pipefail

# Builds unmodified stock llama.cpp and whisper.cpp native libraries outside
# git and places them into voice_assistant_native's gitignored prebuilt drop
# folders so Flutter embeds them automatically with zero MDM dependency.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

PLATFORM=""
WORK_DIR="${HOME}/.cache/voice_assistant_sdk_native_build"
ANDROID_NDK="${ANDROID_NDK_HOME:-}"
LLAMA_DIR=""
WHISPER_DIR=""

usage() {
  cat <<'EOF'
Usage: ./scripts/build_native_libs.sh --platform <android|ios|macos> [options]

Options:
  --platform <android|ios|macos>  Target platform (required)
  --work-dir <dir>                Scratch build/clone dir outside git
                                  (default: ~/.cache/voice_assistant_sdk_native_build)
  --android-ndk <path>            Android NDK r28+ path (default: $ANDROID_NDK_HOME)
  --llama-dir <path>              Existing stock llama.cpp checkout
  --whisper-dir <path>            Existing stock whisper.cpp checkout
  -h, --help                      Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --platform)
      PLATFORM="${2:-}"
      shift 2
      ;;
    --work-dir)
      WORK_DIR="${2:-}"
      shift 2
      ;;
    --android-ndk)
      ANDROID_NDK="${2:-}"
      shift 2
      ;;
    --llama-dir)
      LLAMA_DIR="${2:-}"
      shift 2
      ;;
    --whisper-dir)
      WHISPER_DIR="${2:-}"
      shift 2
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

if [[ -z "${PLATFORM}" ]]; then
  echo "ERROR: --platform <android|ios|macos> is required." >&2
  usage >&2
  exit 1
fi

ensure_repo() {
  local name="$1"
  local url="$2"
  local provided="$3"
  if [[ -n "${provided}" ]]; then
    if [[ ! -d "${provided}" ]]; then
      echo "ERROR: ${name} directory does not exist: ${provided}" >&2
      exit 1
    fi
    echo "${provided}"
    return
  fi
  local target="${WORK_DIR}/${name}"
  if [[ ! -d "${target}/.git" ]]; then
    mkdir -p "${WORK_DIR}"
    git clone --depth 1 "${url}" "${target}" >/dev/null
  fi
  echo "${target}"
}

build_macos() {
  if ! command -v brew >/dev/null 2>&1; then
    echo "ERROR: Homebrew is required for macOS local setup." >&2
    exit 1
  fi
  if [[ ! -f /opt/homebrew/lib/libllama.dylib || ! -f /opt/homebrew/lib/libwhisper.dylib ]]; then
    brew install llama.cpp whisper-cpp
  fi
  cat <<'EOF'
macOS stock native libraries ready:
  VOICE_ASSISTANT_LLAMA_LIB=/opt/homebrew/lib/libllama.dylib
  VOICE_ASSISTANT_WHISPER_LIB=/opt/homebrew/lib/libwhisper.dylib
EOF
}

build_android() {
  if [[ -z "${ANDROID_NDK}" || ! -d "${ANDROID_NDK}" ]]; then
    echo "ERROR: Set ANDROID_NDK_HOME or pass --android-ndk <NDK r28+ path>." >&2
    exit 1
  fi
  if ! command -v cmake >/dev/null 2>&1; then
    echo "ERROR: cmake is required to cross-compile Android libraries." >&2
    exit 1
  fi

  local llama_src whisper_src
  llama_src="$(ensure_repo "llama.cpp" "https://github.com/ggml-org/llama.cpp.git" "${LLAMA_DIR}")"
  whisper_src="$(ensure_repo "whisper.cpp" "https://github.com/ggml-org/whisper.cpp.git" "${WHISPER_DIR}")"

  local jni_out="${REPO_ROOT}/packages/voice_assistant_native/android/src/main/jniLibs/arm64-v8a"
  local llama_build="${WORK_DIR}/build-android-llama"
  local whisper_build="${WORK_DIR}/build-android-whisper"
  mkdir -p "${jni_out}" "${llama_build}" "${whisper_build}"

  local common_flags=(
    "-DCMAKE_TOOLCHAIN_FILE=${ANDROID_NDK}/build/cmake/android.toolchain.cmake"
    "-DANDROID_ABI=arm64-v8a"
    "-DANDROID_PLATFORM=android-26"
    "-DANDROID_STL=c++_shared"
    "-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON"
    "-DCMAKE_SHARED_LINKER_FLAGS=-Wl,-z,max-page-size=16384"
    "-DCMAKE_BUILD_TYPE=Release"
    "-DBUILD_SHARED_LIBS=ON"
    "-DGGML_OPENMP=OFF"
  )

  cmake -S "${llama_src}" -B "${llama_build}" "${common_flags[@]}" \
    -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_SERVER=OFF \
    -DLLAMA_BUILD_TOOLS=OFF \
    -DLLAMA_CURL=OFF
  cmake --build "${llama_build}" --config Release -j

  cmake -S "${whisper_src}" -B "${whisper_build}" "${common_flags[@]}" \
    -DWHISPER_BUILD_TESTS=OFF \
    -DWHISPER_BUILD_EXAMPLES=OFF \
    -DWHISPER_BUILD_SERVER=OFF
  cmake --build "${whisper_build}" --config Release -j

  find "${llama_build}" "${whisper_build}" -maxdepth 4 -type f -name '*.so' \
    -exec cp -f {} "${jni_out}/" \;

  cat <<EOF

Copied Android arm64-v8a libraries into (gitignored):
  ${jni_out}

Verify 16 KB ELF alignment with NDK readelf:
  "${ANDROID_NDK}/toolchains/llvm/prebuilt/*/bin/llvm-readelf" -l "${jni_out}/libllama.so" | grep LOAD
  "${ANDROID_NDK}/toolchains/llvm/prebuilt/*/bin/llvm-readelf" -l "${jni_out}/libwhisper.so" | grep LOAD
EOF
}

build_ios() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "ERROR: iOS xcframework builds require macOS and Xcode." >&2
    exit 1
  fi

  local llama_src whisper_src
  llama_src="$(ensure_repo "llama.cpp" "https://github.com/ggml-org/llama.cpp.git" "${LLAMA_DIR}")"
  whisper_src="$(ensure_repo "whisper.cpp" "https://github.com/ggml-org/whisper.cpp.git" "${WHISPER_DIR}")"

  local fw_out="${REPO_ROOT}/packages/voice_assistant_native/ios/Frameworks"
  mkdir -p "${fw_out}"

  (cd "${llama_src}" && ./build-xcframework.sh)
  (cd "${whisper_src}" && ./build-xcframework.sh)

  if [[ -d "${llama_src}/build-apple/llama.xcframework" ]]; then
    rm -rf "${fw_out}/llama.xcframework"
    cp -R "${llama_src}/build-apple/llama.xcframework" "${fw_out}/llama.xcframework"
  fi
  if [[ -d "${whisper_src}/build-apple/whisper.xcframework" ]]; then
    rm -rf "${fw_out}/whisper.xcframework"
    cp -R "${whisper_src}/build-apple/whisper.xcframework" "${fw_out}/whisper.xcframework"
  fi

  cat <<EOF

Copied iOS xcframeworks into (gitignored):
  ${fw_out}
Run 'pod install' in your host app's ios/ directory — voice_assistant_native.podspec
auto-discovers frameworks placed in ios/Frameworks/.
EOF
}

case "${PLATFORM}" in
  macos)
    build_macos
    ;;
  android)
    build_android
    ;;
  ios)
    build_ios
    ;;
  *)
    echo "ERROR: Unsupported --platform '${PLATFORM}' (expected android, ios, or macos)." >&2
    exit 1
    ;;
esac
