#!/usr/bin/env bash
# =============================================================
# env.sh — Shared environment configuration
# Source this file from every other build script.
# =============================================================
set -euo pipefail

# ── Reproducibility ──────────────────────────────────────────
export SOURCE_DATE_EPOCH=1700000000
export TZ=UTC
export LC_ALL=C

# ── Script / repo paths ───────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export REPO_ROOT
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

export DEPS_DIR="${REPO_ROOT}/deps"
export VERSIONS_FILE="${DEPS_DIR}/versions.txt"
export SOURCES_DIR="${REPO_ROOT}/sources"
export BUILD_DIR="${REPO_ROOT}/build"
export OUTPUT_DIR="${REPO_ROOT}/output"
export JNI_DIR="${REPO_ROOT}/jni"
export TOOLCHAIN_DIR="${REPO_ROOT}/toolchain"

# ── Parallelism ───────────────────────────────────────────────
export NPROC
NPROC="$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
export MAKEFLAGS="-j${NPROC}"

# ── Load version pins ─────────────────────────────────────────
# shellcheck source=/dev/null
source "${VERSIONS_FILE}"

# ── Android NDK ───────────────────────────────────────────────
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${HOME}/android-ndk-${NDK_VERSION}}"
export ANDROID_API="${ANDROID_API:-21}"

# ── Target architectures ──────────────────────────────────────
# Each target is: <abi>:<triple>:<arch>:<extra_cflags>
export TARGETS=(
  "arm64-v8a:aarch64-linux-android:aarch64:-march=armv8-a"
  "armeabi-v7a:armv7a-linux-androideabi:arm:-march=armv7-a -mfpu=neon -mthumb"
)

# ── Helper: set per-target cross-compile variables ────────────
# Usage: setup_target "arm64-v8a:aarch64-linux-android:aarch64:-march=armv8-a"
setup_target() {
  local spec="$1"
  export TARGET_ABI
  export TARGET_TRIPLE
  export TARGET_ARCH
  export TARGET_EXTRA_CFLAGS
  IFS=':' read -r TARGET_ABI TARGET_TRIPLE TARGET_ARCH TARGET_EXTRA_CFLAGS <<< "$spec"

  export TOOLCHAIN="${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/linux-x86_64"
  export SYSROOT="${TOOLCHAIN}/sysroot"

  # Tool prefix depends on ABI
  if [[ "${TARGET_ABI}" == "armeabi-v7a" ]]; then
    export TOOL_PREFIX="armv7a-linux-androideabi${ANDROID_API}"
    export AR_PREFIX="arm-linux-androideabi"
  else
    export TOOL_PREFIX="${TARGET_TRIPLE}${ANDROID_API}"
    export AR_PREFIX="${TARGET_TRIPLE}"
  fi

  export CC="${TOOLCHAIN}/bin/${TOOL_PREFIX}-clang"
  export CXX="${TOOLCHAIN}/bin/${TOOL_PREFIX}-clang++"
  export AR="${TOOLCHAIN}/bin/llvm-ar"
  export RANLIB="${TOOLCHAIN}/bin/llvm-ranlib"
  export STRIP="${TOOLCHAIN}/bin/llvm-strip"
  export NM="${TOOLCHAIN}/bin/llvm-nm"
  export LD="${TOOLCHAIN}/bin/ld.lld"
  export AS="${CC}"

  export HOST_TRIPLE="${TARGET_TRIPLE}"

  # Installation prefix for this ABI
  export INSTALL_DIR="${DEPS_DIR}/install/${TARGET_ABI}"
  export PKG_CONFIG_PATH="${INSTALL_DIR}/lib/pkgconfig"
  export PKG_CONFIG_LIBDIR="${PKG_CONFIG_PATH}"
  export PKG_CONFIG_SYSROOT_DIR="${SYSROOT}"

  # Compiler flags — optimise for size (Android), reproducible
  export BASE_CFLAGS="-Os -fPIC ${TARGET_EXTRA_CFLAGS} \
    --sysroot=${SYSROOT} \
    -DANDROID -D__ANDROID_API__=${ANDROID_API} \
    -fdebug-prefix-map=${REPO_ROOT}=. \
    -ffile-prefix-map=${REPO_ROOT}=. \
    -Wno-unused-command-line-argument"
  export BASE_CXXFLAGS="${BASE_CFLAGS} -std=c++17"
  export BASE_LDFLAGS="-fPIC --sysroot=${SYSROOT}"

  export CFLAGS="${BASE_CFLAGS}"
  export CXXFLAGS="${BASE_CXXFLAGS}"
  export LDFLAGS="${BASE_LDFLAGS}"

  # Build sub-directory names
  export BUILD_SUBDIR="${BUILD_DIR}/${TARGET_ABI}"
  export ENGINES_BUILD_DIR="${BUILD_SUBDIR}/engines"
  export DEPS_BUILD_DIR="${BUILD_SUBDIR}/deps"
}

# ── Helper: verify SHA-256 checksum ──────────────────────────
verify_sha256() {
  local file="$1"
  local expected="$2"
  if [[ "${expected}" == "VERIFY_ON_FIRST_RUN" ]]; then
    echo "[WARN] SHA256 not pinned for ${file}; skipping verification" >&2
    return 0
  fi
  local actual
  actual="$(sha256sum "${file}" | awk '{print $1}')"
  if [[ "${actual}" != "${expected}" ]]; then
    echo "[ERROR] SHA256 mismatch for ${file}" >&2
    echo "  expected: ${expected}" >&2
    echo "  got:      ${actual}" >&2
    return 1
  fi
  echo "[OK] SHA256 verified: ${file}"
}

# ── Helper: download with retry and verification ──────────────
download_verify() {
  local url="$1"
  local dest="$2"
  local sha256="$3"
  local fallback="${4:-}"
  local pkg
  pkg="$(basename "${dest}")"
  if [[ -f "${dest}" ]]; then
    echo "[SKIP] Already downloaded: ${dest}"
    verify_sha256 "${dest}" "${sha256}"
    return 0
  fi
  echo "[DOWN] [${pkg}] from ${url}"
  if ! curl -fsSL --retry 5 --retry-delay 3 -o "${dest}" "${url}"; then
    echo "[WARN] [${pkg}]: primary URL failed (${url})" >&2
    if [[ -n "${fallback}" ]]; then
      echo "[DOWN] [${pkg}]: trying fallback ${fallback}" >&2
      curl -fsSL --retry 5 --retry-delay 3 -o "${dest}" "${fallback}"
    else
      echo "[ERROR] [${pkg}]: download failed and no fallback URL configured" >&2
      return 1
    fi
  fi
  verify_sha256 "${dest}" "${sha256}"
}

# ── Helper: unpack archive ────────────────────────────────────
unpack_archive() {
  local archive="$1"
  local dest_dir="$2"
  if [[ -d "${dest_dir}" ]]; then
    echo "[SKIP] Already unpacked: ${dest_dir}"
    return 0
  fi
  echo "[UNPACK] ${archive} -> ${dest_dir}"
  mkdir -p "${dest_dir}"
  case "${archive}" in
    *.tar.gz|*.tgz) tar -xzf "${archive}" -C "${dest_dir}" --strip-components=1 ;;
    *.tar.xz)       tar -xJf "${archive}" -C "${dest_dir}" --strip-components=1 ;;
    *.tar.bz2)      tar -xjf "${archive}" -C "${dest_dir}" --strip-components=1 ;;
    *.zip)          unzip -q "${archive}" -d "${dest_dir}" ;;
    *) echo "[ERROR] Unknown archive format: ${archive}" >&2; return 1 ;;
  esac
}

echo "[ENV] Loaded — REPO_ROOT=${REPO_ROOT}"
