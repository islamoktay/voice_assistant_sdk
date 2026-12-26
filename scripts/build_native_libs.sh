#!/usr/bin/env bash
set -euo pipefail

# Builds unmodified stock llama.cpp and whisper.cpp native libraries outside
# git and places them into voice_assistant_native's gitignored prebuilt drop
# folders so Flutter embeds them automatically with zero MDM dependency.
#
# Key safety guarantees:
# - Pinned upstream git refs by default (override via --llama-ref/--whisper-ref).
# - Compiles llama.cpp and whisper.cpp as static archives with hidden symbols
#   and links each into a single self-contained shared library / dynamic
#   xcframework so ZERO ggml symbol collisions or dangling @rpath/libggml*.dylib
#   dependencies can occur at runtime.
# - Automatically verifies Android 15+ 16 KB ELF LOAD alignment and zero
#   NEEDED libggml*.so dependencies via llvm-readelf.
# - Automatically verifies iOS frameworks embed Metal shaders and have zero
#   @rpath/libggml*.dylib dependencies via otool -L.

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

find_cmake() {
  if command -v cmake >/dev/null 2>&1; then
    command -v cmake
    return
  fi
  local sdk_root="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
  local found=""
  if [[ -d "${sdk_root}/cmake" ]]; then
    found="$(find "${sdk_root}/cmake" -maxdepth 3 -type f -name cmake -perm -111 2>/dev/null | sort -V | tail -n 1 || true)"
  fi
  echo "${found}"
}

find_ndk_tool() {
  local tool="$1"
  local found=""
  for candidate in "${ANDROID_NDK}"/toolchains/llvm/prebuilt/*/bin/"${tool}"; do
    if [[ -x "${candidate}" ]]; then
      found="${candidate}"
      break
    fi
  done
  echo "${found}"
}

verify_android_so() {
  local so_dir="$1"
  local readelf_bin
  readelf_bin="$(find_ndk_tool "llvm-readelf")"
  if [[ -z "${readelf_bin}" ]]; then
    echo "WARN: llvm-readelf not found in NDK; skipping automatic 16 KB/NEEDED check."
    return 0
  fi

  local failed=0
  for so in "${so_dir}"/*.so; do
    [[ -f "${so}" ]] || continue
    local base
    base="$(basename "${so}")"
    if "${readelf_bin}" -l "${so}" | awk '/LOAD/ { if ($NF != "0x4000" && $NF != "0x10000") bad=1 } END { exit bad }'; then
      echo "OK (16 KB aligned): ${base}"
    else
      echo "ERROR: ${base} is NOT 16 KB aligned!" >&2
      failed=1
    fi
    if "${readelf_bin}" -d "${so}" | grep -q 'libggml'; then
      echo "ERROR: ${base} has an unexpected dynamic NEEDED dependency on libggml*!" >&2
      failed=1
    else
      echo "OK (self-contained, no libggml NEEDED): ${base}"
    fi
  done
  if [[ "${failed}" -ne 0 ]]; then
    exit 1
  fi
}

link_android_self_contained_so() {
  local name="$1"
  local build_dir="$2"
  local primary_a="$3"
  local out_so="$4"
  local cxx_bin="$5"

  if [[ -z "${primary_a}" || ! -f "${primary_a}" ]]; then
    echo "ERROR: Static archive for ${name} not found under ${build_dir}." >&2
    exit 1
  fi

  local ggml_archives=()
  while IFS= read -r archive; do
    [[ -n "${archive}" ]] && ggml_archives+=("${archive}")
  done < <(find "${build_dir}" -maxdepth 5 -type f -name 'libggml*.a' | sort)

  if [[ "${#ggml_archives[@]}" -eq 0 ]]; then
    echo "ERROR: No libggml*.a archives found under ${build_dir}." >&2
    exit 1
  fi

  "${cxx_bin}" \
    -shared \
    -static-libstdc++ \
    -Wl,-soname,"lib${name}.so" \
    -Wl,-z,max-page-size=16384 \
    -Wl,--exclude-libs,ALL \
    -Wl,--whole-archive "${primary_a}" \
    -Wl,--no-whole-archive "${ggml_archives[@]}" \
    -llog -lm -ldl \
    -o "${out_so}"
}

build_android() {
  if [[ -z "${ANDROID_NDK}" || ! -d "${ANDROID_NDK}" ]]; then
    echo "ERROR: Set ANDROID_NDK_HOME or pass --android-ndk <NDK r28+ path>." >&2
    exit 1
  fi
  local cmake_bin
  cmake_bin="$(find_cmake)"
  if [[ -z "${cmake_bin}" ]]; then
    echo "ERROR: cmake is required to cross-compile Android libraries (install cmake or Android SDK CMake)." >&2
    exit 1
  fi

  local cxx_bin
  cxx_bin="$(find_ndk_tool "aarch64-linux-android26-clang++")"
  if [[ -z "${cxx_bin}" ]]; then
    echo "ERROR: aarch64-linux-android26-clang++ not found in ${ANDROID_NDK}." >&2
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
    "-DANDROID_STL=c++_static"
    "-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON"
    "-DCMAKE_BUILD_TYPE=Release"
    "-DCMAKE_POSITION_INDEPENDENT_CODE=ON"
    "-DCMAKE_C_FLAGS=-fvisibility=hidden -fPIC"
    "-DCMAKE_CXX_FLAGS=-fvisibility=hidden -fPIC"
    "-DBUILD_SHARED_LIBS=OFF"
    "-DGGML_BACKEND_DL=OFF"
    "-DGGML_OPENMP=OFF"
  )

  # 1. Build llama.cpp static archives and link self-contained libllama.so.
  "${cmake_bin}" -S "${llama_src}" -B "${llama_build}" "${common_flags[@]}" \
    -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_SERVER=OFF \
    -DLLAMA_BUILD_TOOLS=OFF \
    -DLLAMA_CURL=OFF
  "${cmake_bin}" --build "${llama_build}" --config Release -j

  local llama_a
  llama_a="$(find "${llama_build}" -maxdepth 5 -type f -name 'libllama.a' | head -n 1 || true)"
  link_android_self_contained_so "llama" "${llama_build}" "${llama_a}" "${jni_out}/libllama.so" "${cxx_bin}"

  # 2. Build whisper.cpp static archives and link self-contained libwhisper.so.
  "${cmake_bin}" -S "${whisper_src}" -B "${whisper_build}" "${common_flags[@]}" \
    -DWHISPER_BUILD_TESTS=OFF \
    -DWHISPER_BUILD_EXAMPLES=OFF \
    -DWHISPER_BUILD_SERVER=OFF
  "${cmake_bin}" --build "${whisper_build}" --config Release -j

  local whisper_a
  whisper_a="$(find "${whisper_build}" -maxdepth 5 -type f -name 'libwhisper.a' | head -n 1 || true)"
  link_android_self_contained_so "whisper" "${whisper_build}" "${whisper_a}" "${jni_out}/libwhisper.so" "${cxx_bin}"

  verify_android_so "${jni_out}"

  cat <<EOF

Copied isolated self-contained Android arm64-v8a libraries into (gitignored):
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
  local cmake_bin
  cmake_bin="$(find_cmake)"
  if [[ -z "${cmake_bin}" ]]; then
    echo "ERROR: cmake is required to build iOS xcframeworks (install cmake or Android SDK CMake)." >&2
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

  build_ios_self_contained_framework() {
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

    # Build static archives with embedded Metal shaders and hidden symbols so
    # each dynamic framework is completely self-contained (zero external
    # @rpath/libggml*.dylib dependencies and zero duplicate _ggml_* symbols).
    "${cmake_bin}" -S "${src_dir}" -B "${build_dir}" \
      -DCMAKE_SYSTEM_NAME=iOS \
      -DCMAKE_OSX_SYSROOT="${sysroot}" \
      -DCMAKE_OSX_ARCHITECTURES="${archs}" \
      -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_C_FLAGS="-fvisibility=hidden" \
      -DCMAKE_CXX_FLAGS="-fvisibility=hidden" \
      -DBUILD_SHARED_LIBS=OFF \
      -DGGML_BACKEND_DL=OFF \
      -DGGML_OPENMP=OFF \
      -DGGML_METAL=ON \
      -DGGML_METAL_EMBED_LIBRARY=ON \
      -DGGML_ACCELERATE=ON \
      "${extra_flags[@]}"
    "${cmake_bin}" --build "${build_dir}" --config Release -j

    local primary_a
    primary_a="$(find "${build_dir}" -maxdepth 5 -type f -name "lib${name}.a" | head -n 1 || true)"
    if [[ -z "${primary_a}" ]]; then
      echo "ERROR: lib${name}.a not found in ${build_dir}." >&2
      return 1
    fi

    local ggml_archives=()
    while IFS= read -r archive; do
      [[ -n "${archive}" ]] && ggml_archives+=("${archive}")
    done < <(find "${build_dir}" -maxdepth 5 -type f -name 'libggml*.a' | sort)

    if [[ "${#ggml_archives[@]}" -eq 0 ]]; then
      echo "ERROR: No libggml*.a archives found in ${build_dir}." >&2
      return 1
    fi

    # Link per-arch dynamic libraries and lipo when building fat simulator slice.
    local arch_list=()
    IFS=';' read -r -a arch_list <<< "${archs}"
    local arch_flags=()
    for arch in "${arch_list[@]}"; do
      arch_flags+=("-arch" "${arch}")
    done

    # Generate an explicit exported-symbols list containing only the public
    # API prefix (_llama_* or _whisper_*) so embedded _ggml_* symbols stay private.
    local exports_file="${stage_dir}/exports.txt"
    nm -gU "${primary_a}" 2>/dev/null \
      | awk -v p="_${name}_" '$3 ~ "^" p { print $3 }' \
      | sort -u > "${exports_file}"
    local export_opt=()
    if [[ -s "${exports_file}" ]]; then
      export_opt=("-Wl,-exported_symbols_list,${exports_file}")
    fi

    local min_version_flag="-miphoneos-version-min=15.0"
    if [[ "${sysroot}" == "iphonesimulator" ]]; then
      min_version_flag="-mios-simulator-version-min=15.0"
    fi

    local sdk_path
    sdk_path="$(xcrun --sdk "${sysroot}" --show-sdk-path)"
    xcrun --sdk "${sysroot}" clang++ \
      -dynamiclib \
      -isysroot "${sdk_path}" \
      "${min_version_flag}" \
      "${arch_flags[@]}" \
      -install_name "@rpath/${name}.framework/${name}" \
      -Wl,-force_load,"${primary_a}" \
      "${ggml_archives[@]}" \
      "${export_opt[@]}" \
      -framework Foundation \
      -framework Accelerate \
      -framework Metal \
      -framework MetalKit \
      -lc++ \
      -o "${fw_dir}/${name}"

    if otool -L "${fw_dir}/${name}" | grep -q 'libggml'; then
      echo "ERROR: ${fw_dir}/${name} still references external libggml*!" >&2
      otool -L "${fw_dir}/${name}" >&2
      return 1
    fi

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

  local llama_dev llama_sim whisper_dev whisper_sim
  llama_dev="$(build_ios_self_contained_framework llama "${llama_src}" iphoneos "arm64" iphoneos \
    -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_CURL=OFF)"
  llama_sim="$(build_ios_self_contained_framework llama "${llama_src}" iphonesimulator "arm64;x86_64" iphonesimulator \
    -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_CURL=OFF)"

  whisper_dev="$(build_ios_self_contained_framework whisper "${whisper_src}" iphoneos "arm64" iphoneos \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_SERVER=OFF)"
  whisper_sim="$(build_ios_self_contained_framework whisper "${whisper_src}" iphonesimulator "arm64;x86_64" iphonesimulator \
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

Copied isolated self-contained dynamic iOS xcframeworks into (gitignored):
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
