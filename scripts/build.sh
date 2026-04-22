#!/usr/bin/env bash
# =============================================================
# build.sh — Top-level orchestrator
#
# Usage:
#   ./scripts/build.sh [--skip-deps] [--skip-engines]
#                      [--skip-formats] [--skip-jni]
#                      [--skip-package] [--verify]
#                      [--abi arm64-v8a|armeabi-v7a|all]
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/env.sh
source "${SCRIPT_DIR}/env.sh"

# ── Defaults ──────────────────────────────────────────────────
DO_DEPS=1
DO_ENGINES=1
DO_FORMATS=1
DO_JNI=1
DO_PACKAGE=1
DO_VERIFY=0
ABI_FILTER="all"

# ── Parse args ────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-deps)    DO_DEPS=0    ;;
    --skip-engines) DO_ENGINES=0 ;;
    --skip-formats) DO_FORMATS=0 ;;
    --skip-jni)     DO_JNI=0     ;;
    --skip-package) DO_PACKAGE=0 ;;
    --verify)       DO_VERIFY=1  ;;
    --abi)          shift; ABI_FILTER="$1" ;;
    *) echo "[WARN] Unknown option: $1" ;;
  esac
  shift
done

# ── Filter TARGETS by ABI ─────────────────────────────────────
if [[ "${ABI_FILTER}" != "all" ]]; then
  FILTERED=()
  for t in "${TARGETS[@]}"; do
    abi="${t%%:*}"
    [[ "${abi}" == "${ABI_FILTER}" ]] && FILTERED+=("${t}")
  done
  TARGETS=("${FILTERED[@]}")
  if [[ ${#TARGETS[@]} -eq 0 ]]; then
    echo "[ERROR] No target matched --abi=${ABI_FILTER}"
    exit 1
  fi
fi

# ── Download TeX Live sources ─────────────────────────────────
download_texlive() {
  local tl_src="${SOURCES_DIR}/texlive"
  local tl_archive="${SOURCES_DIR}/texlive-${TEXLIVE_DATE}-source.tar.xz"
  local stamp="${SOURCES_DIR}/.stamp_texlive"

  [[ -f "${stamp}" ]] && { echo "[SKIP] TeX Live source already downloaded"; return; }

  if [[ ! -f "${tl_archive}" ]]; then
    echo "==> Downloading TeX Live ${TEXLIVE_VERSION} source"
    download_verify "${TEXLIVE_SOURCE_URL}" "${tl_archive}" "${TEXLIVE_SOURCE_SHA256}"
  fi

  if [[ ! -d "${tl_src}" ]]; then
    echo "==> Extracting TeX Live source"
    mkdir -p "${tl_src}"
    tar -xJf "${tl_archive}" -C "${tl_src}" --strip-components=1
  fi

  touch "${stamp}"
  echo "==> TeX Live source ready at ${tl_src}"
}

# ── Install Android NDK ───────────────────────────────────────
ensure_ndk() {
  if [[ -d "${ANDROID_NDK_HOME}" ]]; then
    echo "[SKIP] Android NDK already at ${ANDROID_NDK_HOME}"
    return
  fi

  local ndk_zip="${SOURCES_DIR}/android-ndk-${NDK_VERSION}-linux.zip"
  echo "==> Downloading Android NDK ${NDK_VERSION}"
  download_verify "${NDK_URL}" "${ndk_zip}" "${NDK_SHA256}"

  echo "==> Extracting Android NDK"
  mkdir -p "$(dirname "${ANDROID_NDK_HOME}")"
  unzip -q "${ndk_zip}" -d "$(dirname "${ANDROID_NDK_HOME}")"
  echo "==> NDK at ${ANDROID_NDK_HOME}"
}

# ── JNI shared library build ──────────────────────────────────
build_jni_so() {
  echo ""
  echo "════════════════════════════════════════════════"
  echo "  Building libtexengine.so (JNI)"
  echo "════════════════════════════════════════════════"

  for target_spec in "${TARGETS[@]}"; do
    setup_target "${target_spec}"
    local so_out="${OUTPUT_DIR}/lib/${TARGET_ABI}/libtexengine.so"
    local stamp="${OUTPUT_DIR}/lib/${TARGET_ABI}/.stamp_jni"
    [[ -f "${stamp}" ]] && { echo "[SKIP] libtexengine.so already built for ${TARGET_ABI}"; continue; }

    mkdir -p "${OUTPUT_DIR}/lib/${TARGET_ABI}"

    # Collect all engine static libraries
    local engine_libs=()
    local dep_libs=()

    for eng in pdftex xetex luatex bibtex; do
      local lib="${INSTALL_DIR}/lib/engines/lib${eng}.a"
      [[ -f "${lib}" ]] && engine_libs+=("${lib}")
    done

    # Dependency static libraries (order matters for linker)
    for dep in harfbuzz-icu harfbuzz freetype2 graphite2 icu-i18n icu-uc icu-data png16 lua lzma z; do
      local lib
      # Try pkg-config first, then manual search
      lib="$(PKG_CONFIG_PATH="${PKG_CONFIG_PATH}" pkg-config --static --libs-only-l "${dep}" 2>/dev/null || true)"
      if [[ -z "${lib}" ]]; then
        # Manual fallback
        case "${dep}" in
          harfbuzz-icu) lib="-lharfbuzz-icu" ;;
          harfbuzz)     lib="-lharfbuzz"     ;;
          freetype2)    lib="-lfreetype"      ;;
          graphite2)    lib="-lgraphite2"     ;;
          icu-i18n)     lib="-licui18n"       ;;
          icu-uc)       lib="-licuuc"         ;;
          icu-data)     lib="-licudata"       ;;
          png16)        lib="-lpng16"         ;;
          lua)          lib="-llua"           ;;
          lzma)         lib="-llzma"          ;;
          z)            lib="-lz"             ;;
        esac
      fi
      dep_libs+=("${lib}")
    done

    echo "==> Linking libtexengine.so for ${TARGET_ABI}"

    # Build the JNI wrapper object
    local jni_obj="${BUILD_DIR}/${TARGET_ABI}/texengine_jni.o"
    mkdir -p "$(dirname "${jni_obj}")"

    "${CC}" \
      ${CFLAGS} \
      -I"${INSTALL_DIR}/include" \
      -I"${JNI_DIR}" \
      -c "${JNI_DIR}/texengine.c" \
      -o "${jni_obj}"

    # Link everything into the shared library
    "${CC}" \
      -shared \
      -fPIC \
      ${LDFLAGS} \
      -Wl,--whole-archive \
        "${engine_libs[@]}" \
      -Wl,--no-whole-archive \
      "${jni_obj}" \
      -L"${INSTALL_DIR}/lib" \
      "${dep_libs[@]}" \
      -llog \
      -Wl,--version-script="${JNI_DIR}/texengine.map" \
      -Wl,-soname,libtexengine.so \
      -o "${so_out}"

    "${STRIP}" --strip-debug "${so_out}"
    echo "[OK] ${so_out}"
    touch "${stamp}"
  done
}

# ── Summary ───────────────────────────────────────────────────
print_summary() {
  echo ""
  echo "════════════════════════════════════════════════"
  echo "  Build Complete — Summary"
  echo "════════════════════════════════════════════════"
  echo ""
  echo "Outputs:"
  for target_spec in "${TARGETS[@]}"; do
    local abi="${target_spec%%:*}"
    local so="${OUTPUT_DIR}/lib/${abi}/libtexengine.so"
    if [[ -f "${so}" ]]; then
      local sz
      sz="$(du -sh "${so}" | cut -f1)"
      echo "  ${so} (${sz})"
    fi
  done
  local archive="${OUTPUT_DIR}/texlive-full.tar.xz"
  if [[ -f "${archive}" ]]; then
    local sz
    sz="$(du -sh "${archive}" | cut -f1)"
    echo "  ${archive} (${sz})"
  fi
  echo ""
  echo "SOURCE_DATE_EPOCH = ${SOURCE_DATE_EPOCH}"
  echo "NDK = ${NDK_VERSION}, API = ${ANDROID_API}"
  echo "TeX Live = ${TEXLIVE_VERSION} (${TEXLIVE_DATE})"
}

# ── Main ──────────────────────────────────────────────────────
main() {
  echo "================================================="
  echo "  Android TeX Live Native Build"
  # Intentionally shows actual wall-clock time for build logging purposes.
  # This timestamp is NOT embedded in any build output.
  echo "  Build started: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo "  SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH} (embedded in outputs)"
  echo "================================================="

  mkdir -p "${SOURCES_DIR}" "${BUILD_DIR}" "${OUTPUT_DIR}"

  ensure_ndk
  download_texlive

  [[ "${DO_DEPS}" -eq 1 ]]    && "${SCRIPT_DIR}/build-deps.sh"
  [[ "${DO_ENGINES}" -eq 1 ]] && "${SCRIPT_DIR}/build-engines.sh"
  [[ "${DO_FORMATS}" -eq 1 ]] && "${SCRIPT_DIR}/build-formats.sh"
  [[ "${DO_JNI}" -eq 1 ]]     && build_jni_so
  [[ "${DO_PACKAGE}" -eq 1 ]] && "${SCRIPT_DIR}/package-assets.sh"
  [[ "${DO_VERIFY}" -eq 1 ]]  && "${SCRIPT_DIR}/verify.sh"

  print_summary
}

main "$@"
