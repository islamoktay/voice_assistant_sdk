#!/usr/bin/env bash
set -euo pipefail

# Builds unmodified stock llama.cpp and whisper.cpp native libraries outside
# git and places them into voice_assistant_native's gitignored prebuilt drop
# folders so Flutter embeds them automatically with zero MDM dependency.
#
# Key safety guarantees:
# - Pinned upstream git refs by default (override via --llama-ref/--whisper-ref).
# - Avoids overwriting llama.cpp's libggml*.so with whisper.cpp's libggml*.so
#   by building whisper.cpp with static hidden-symbol ggml into libwhisper.so.
# - Automatically verifies Android 15+ 16 KB ELF LOAD alignment via llvm-readelf.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

PLATFORM=""
WORK_DIR="${HOME}/.cache/voice_assistant_sdk_native_build"
ANDROID_NDK="${ANDROID_NDK_HOME:-}"
LLAMA_DIR=""
WHISPER_DIR=""
# Pinned reproducible defaults matching the stock C ABI mirrored in Dart FFI.
LLAMA_REF="${VOICE_ASSISTANT_LLAMA_REF:-v1.2.0}"
WHISPER_REF="${VOICE_ASSISTANT_WHISPER_REF:-v1.9.6}"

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
  --llama-ref <ref>               Pinned llama.cpp tag/commit (default: v1.2.0)
  --whisper-ref <ref>             Pinned whisper.cpp tag/commit (default: v1.9.6)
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
    --llama-ref)
      LLAMA_REF="${2:-}"
      shift 2
      ;;
    --whisper-ref)
      WHISPER_REF="${2:-}"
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
  local ref="$4"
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
    git clone --depth 1 --branch "${ref}" "${url}" "${target}" >/dev/null 2>&1 \
      || {
        git clone "${url}" "${target}" >/dev/null
        (cd "${target}" && git checkout --detach "${ref}" >/dev/null)
      }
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

verify_android_16kb_alignment() {
  local so_dir="$1"
  local readelf_bin=""
  for candidate in "${ANDROID_NDK}"/toolchains/llvm/prebuilt/*/bin/llvm-readelf; do
    if [[ -x "${candidate}" ]]; then
      readelf_bin="${candidate}"
      break
    fi
  done
  if [[ -z "${readelf_bin}" ]]; then
    echo "WARN: llvm-readelf not found in NDK; skipping automatic 16 KB check."
    return 0
  fi

  local failed=0
  for so in "${so_dir}"/*.so; do
    [[ -f "${so}" ]] || continue
    if "${readelf_bin}" -l "${so}" | awk '/LOAD/ { if ($NF != "0x4000" && $NF != "0x10000") bad=1 } END { exit bad }'; then
      echo "OK (16 KB aligned): $(basename "${so}")"
    else
      echo "ERROR: $(basename "${so}") is NOT 16 KB aligned!" >&2
      failed=1
    fi
  done
  if [[ "${failed}" -ne 0 ]]; then
    exit 1
  fi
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
  llama_src="$(ensure_repo "llama.cpp" "https://github.com/ggml-org/llama.cpp.git" "${LLAMA_DIR}" "${LLAMA_REF}")"
  whisper_src="$(ensure_repo "whisper.cpp" "https://github.com/ggml-org/whisper.cpp.git" "${WHISPER_DIR}" "${WHISPER_REF}")"

  local jni_out="${REPO_ROOT}/packages/voice_assistant_native/android/src/main/jniLibs/arm64-v8a"
  local llama_build="${WORK_DIR}/build-android-llama"
  local whisper_build="${WORK_DIR}/build-android-whisper"
  mkdir -p "${jni_out}" "${llama_build}" "${whisper_build}"
  rm -f "${jni_out}"/*.so

  local common_flags=(
    "-DCMAKE_TOOLCHAIN_FILE=${ANDROID_NDK}/build/cmake/android.toolchain.cmake"
    "-DANDROID_ABI=arm64-v8a"
    "-DANDROID_PLATFORM=android-26"
    "-DANDROID_STL=c++_shared"
    "-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON"
    "-DCMAKE_BUILD_TYPE=Release"
    "-DGGML_OPENMP=OFF"
  )

  # 1. Build llama.cpp with shared libllama.so + shared libggml*.so.
  cmake -S "${llama_src}" -B "${llama_build}" "${common_flags[@]}" \
    "-DCMAKE_SHARED_LINKER_FLAGS=-Wl,-z,max-page-size=16384" \
    -DBUILD_SHARED_LIBS=ON \
    -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_SERVER=OFF \
    -DLLAMA_BUILD_TOOLS=OFF \
    -DLLAMA_CURL=OFF
  cmake --build "${llama_build}" --config Release -j

  # Copy llama.cpp's shared libraries first (explicitly preserving ggml*).
  find "${llama_build}" -maxdepth 4 -type f \( -name 'libllama.so' -o -name 'libggml*.so' \) \
    -exec cp -f {} "${jni_out}/" \;

  # 2. Build whisper.cpp isolating its ggml statically with hidden symbols so
  #    it NEVER overwrites or collides with llama.cpp's libggml*.so.
  cmake -S "${whisper_src}" -B "${whisper_build}" "${common_flags[@]}" \
    "-DCMAKE_SHARED_LINKER_FLAGS=-Wl,-z,max-page-size=16384 -Wl,--exclude-libs,ALL" \
    "-DCMAKE_C_FLAGS=-fvisibility=hidden" \
    "-DCMAKE_CXX_FLAGS=-fvisibility=hidden" \
    -DBUILD_SHARED_LIBS=ON \
    -DGGML_SHARED=OFF \
    -DGGML_STATIC=ON \
    -DWHISPER_BUILD_TESTS=OFF \
    -DWHISPER_BUILD_EXAMPLES=OFF \
    -DWHISPER_BUILD_SERVER=OFF
  cmake --build "${whisper_build}" --config Release -j

  # Copy ONLY libwhisper.so (never overwrite libggml*.so from llama.cpp).
  local whisper_so
  whisper_so="$(find "${whisper_build}" -maxdepth 4 -type f -name 'libwhisper.so' | head -n 1 || true)"
  if [[ -z "${whisper_so}" ]]; then
    echo "ERROR: libwhisper.so was not produced under ${whisper_build}." >&2
    exit 1
  fi
  cp -f "${whisper_so}" "${jni_out}/libwhisper.so"

  verify_android_16kb_alignment "${jni_out}"

  cat <<EOF

Copied isolated Android arm64-v8a libraries into (gitignored):
  ${jni_out}
  llama.cpp ref:   ${LLAMA_REF}
  whisper.cpp ref: ${WHISPER_REF}
EOF
}

build_ios() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "ERROR: iOS xcframework builds require macOS and Xcode." >&2
    exit 1
  fi
  if ! command -v cmake >/dev/null 2>&1; then
    echo "ERROR: cmake is required to build iOS xcframeworks." >&2
    exit 1
  fi
  if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "ERROR: xcodebuild is required to package iOS xcframeworks." >&2
    exit 1
  fi

  local llama_src whisper_src
  llama_src="$(ensure_repo "llama.cpp" "https://github.com/ggml-org/llama.cpp.git" "${LLAMA_DIR}" "${LLAMA_REF}")"
  whisper_src="$(ensure_repo "whisper.cpp" "https://github.com/ggml-org/whisper.cpp.git" "${WHISPER_DIR}" "${WHISPER_REF}")"

  local fw_out="${REPO_ROOT}/packages/voice_assistant_native/ios/Frameworks"
  local ios_work="${WORK_DIR}/build-ios"
  mkdir -p "${fw_out}" "${ios_work}"

  build_ios_dynamic_framework() {
    local name="$1"
    local src_dir="$2"
    local sdk="$3"
    local archs="$4"
    local sysroot="$5"
    shift 5
    local extra_flags=("$@")

    local build_dir="${ios_work}/${name}-${sdk}"
    local stage_dir="${ios_work}/stage-${name}-${sdk}"
    local fw_dir="${stage_dir}/${name}.framework"
    rm -rf "${build_dir}" "${stage_dir}"
    mkdir -p "${build_dir}" "${fw_dir}/Headers"

    cmake -S "${src_dir}" -B "${build_dir}" \
      -DCMAKE_SYSTEM_NAME=iOS \
      -DCMAKE_OSX_SYSROOT="${sysroot}" \
      -DCMAKE_OSX_ARCHITECTURES="${archs}" \
      -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX="${stage_dir}/install" \
      -DCMAKE_FRAMEWORK=ON \
      -DBUILD_SHARED_LIBS=ON \
      -DGGML_OPENMP=OFF \
      -DGGML_METAL=ON \
      -DGGML_ACCELERATE=ON \
      "${extra_flags[@]}"
    cmake --build "${build_dir}" --config Release -j

    local produced_fw
    produced_fw="$(find "${build_dir}" -maxdepth 4 -type d -name "${name}.framework" | head -n 1 || true)"
    if [[ -n "${produced_fw}" ]]; then
      cp -R "${produced_fw}" "${stage_dir}/"
      echo "${stage_dir}/${name}.framework"
      return 0
    fi

    local dylib
    dylib="$(find "${build_dir}" -maxdepth 4 -type f -name "lib${name}.dylib" | head -n 1 || true)"
    if [[ -z "${dylib}" ]]; then
      echo "ERROR: Neither ${name}.framework nor lib${name}.dylib found in ${build_dir}." >&2
      return 1
    fi
    cp "${dylib}" "${fw_dir}/${name}"
    install_name_tool -id "@rpath/${name}.framework/${name}" "${fw_dir}/${name}"
    if [[ -d "${src_dir}/include" ]]; then
      cp -R "${src_dir}/include/"* "${fw_dir}/Headers/" 2>/dev/null || true
    fi
    cat > "${fw_dir}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>${name}</string>
  <key>CFBundleIdentifier</key>
  <string>com.voiceassistant.native.${name}</string>
  <key>CFBundleName</key>
  <string>${name}</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>MinimumOSVersion</key>
  <string>15.0</string>
</dict>
</plist>
PLIST
    echo "${fw_dir}"
  }

  # Build dynamic frameworks with hidden ggml symbols inside whisper.framework
  # so linking both llama.xcframework and whisper.xcframework into one iOS app
  # never triggers duplicate _ggml_* linker symbol collisions.
  local llama_dev llama_sim whisper_dev whisper_sim
  llama_dev="$(build_ios_dynamic_framework llama "${llama_src}" iphoneos "arm64" iphoneos \
    -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_CURL=OFF)"
  llama_sim="$(build_ios_dynamic_framework llama "${llama_src}" iphonesimulator "arm64;x86_64" iphonesimulator \
    -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_CURL=OFF)"

  whisper_dev="$(build_ios_dynamic_framework whisper "${whisper_src}" iphoneos "arm64" iphoneos \
    -DCMAKE_C_FLAGS="-fvisibility=hidden" -DCMAKE_CXX_FLAGS="-fvisibility=hidden" \
    -DGGML_SHARED=OFF -DGGML_STATIC=ON \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_SERVER=OFF)"
  whisper_sim="$(build_ios_dynamic_framework whisper "${whisper_src}" iphonesimulator "arm64;x86_64" iphonesimulator \
    -DCMAKE_C_FLAGS="-fvisibility=hidden" -DCMAKE_CXX_FLAGS="-fvisibility=hidden" \
    -DGGML_SHARED=OFF -DGGML_STATIC=ON \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_SERVER=OFF)"

  rm -rf "${fw_out}/llama.xcframework" "${fw_out}/whisper.xcframework"
  xcodebuild -create-xcframework \
    -framework "${llama_dev}" \
    -framework "${llama_sim}" \
    -output "${fw_out}/llama.xcframework"
  xcodebuild -create-xcframework \
    -framework "${whisper_dev}" \
    -framework "${whisper_sim}" \
    -output "${fw_out}/whisper.xcframework"

  cat <<EOF

Copied isolated dynamic iOS xcframeworks into (gitignored):
  ${fw_out}
  llama.cpp ref:   ${LLAMA_REF}
  whisper.cpp ref: ${WHISPER_REF}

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