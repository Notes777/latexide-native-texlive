#!/usr/bin/env bash
# =============================================================
# build-deps.sh — Cross-compile all TeX Live dependencies
#                 for each Android ABI target.
#
# Builds (all static):
#   zlib, libpng, freetype2, harfbuzz, ICU 4C,
#   graphite2, lua 5.4, xz/liblzma, kpathsea
#
# Installs each to: deps/install/<abi>/
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/env.sh
source "${SCRIPT_DIR}/env.sh"

mkdir -p "${SOURCES_DIR}" "${OUTPUT_DIR}"

# ─────────────────────────────────────────────────────────────
# Download all source archives (once, ABI-independent)
# ─────────────────────────────────────────────────────────────
download_sources() {
  echo "==> Downloading dependency sources"
  download_verify "${ZLIB_URL}"      "${SOURCES_DIR}/zlib-${ZLIB_VERSION}.tar.gz"    "${ZLIB_SHA256}"    "${ZLIB_URL_FALLBACK:-}"
  download_verify "${LIBPNG_URL}"    "${SOURCES_DIR}/libpng-${LIBPNG_VERSION}.tar.gz"  "${LIBPNG_SHA256}"  "${LIBPNG_URL_FALLBACK:-}"
  download_verify "${FREETYPE_URL}"  "${SOURCES_DIR}/freetype-${FREETYPE_VERSION}.tar.gz" "${FREETYPE_SHA256}" "${FREETYPE_URL_FALLBACK:-}"
  download_verify "${HARFBUZZ_URL}"  "${SOURCES_DIR}/harfbuzz-${HARFBUZZ_VERSION}.tar.xz" "${HARFBUZZ_SHA256}"
  download_verify "${ICU_URL}"       "${SOURCES_DIR}/icu4c-${ICU_VERSION}.tgz"         "${ICU_SHA256}"
  download_verify "${GRAPHITE2_URL}" "${SOURCES_DIR}/graphite2-${GRAPHITE2_VERSION}.tgz" "${GRAPHITE2_SHA256}"
  download_verify "${LUA_URL}"       "${SOURCES_DIR}/lua-${LUA_VERSION}.tar.gz"        "${LUA_SHA256}"
  download_verify "${XZ_URL}"        "${SOURCES_DIR}/xz-${XZ_VERSION}.tar.xz"          "${XZ_SHA256}"
  echo "==> All source archives present"
}

# ─────────────────────────────────────────────────────────────
# zlib
# ─────────────────────────────────────────────────────────────
build_zlib() {
  local bdir="${DEPS_BUILD_DIR}/zlib"
  local stamp="${INSTALL_DIR}/.stamp_zlib"
  [[ -f "${stamp}" ]] && { echo "[SKIP] zlib already built for ${TARGET_ABI}"; return; }

  echo "==> Building zlib ${ZLIB_VERSION} for ${TARGET_ABI}"
  unpack_archive "${SOURCES_DIR}/zlib-${ZLIB_VERSION}.tar.gz" "${bdir}"

  pushd "${bdir}" > /dev/null
  CFLAGS="${CFLAGS}" \
  CC="${CC}" \
  AR="${AR}" \
  RANLIB="${RANLIB}" \
  ./configure \
    --prefix="${INSTALL_DIR}" \
    --static
  make ${MAKEFLAGS}
  make install
  # Remove shared libs if accidentally built
  rm -f "${INSTALL_DIR}/lib/libz.so"*
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# libpng
# ─────────────────────────────────────────────────────────────
build_libpng() {
  local bdir="${DEPS_BUILD_DIR}/libpng"
  local stamp="${INSTALL_DIR}/.stamp_libpng"
  [[ -f "${stamp}" ]] && { echo "[SKIP] libpng already built for ${TARGET_ABI}"; return; }

  echo "==> Building libpng ${LIBPNG_VERSION} for ${TARGET_ABI}"
  unpack_archive "${SOURCES_DIR}/libpng-${LIBPNG_VERSION}.tar.gz" "${bdir}"

  pushd "${bdir}" > /dev/null
  ./configure \
    --host="${HOST_TRIPLE}" \
    --prefix="${INSTALL_DIR}" \
    --enable-static \
    --disable-shared \
    --with-zlib-prefix="${INSTALL_DIR}" \
    CC="${CC}" \
    CFLAGS="${CFLAGS}" \
    AR="${AR}" \
    RANLIB="${RANLIB}"
  make ${MAKEFLAGS}
  make install
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# FreeType 2 (first pass — without HarfBuzz, for bootstrapping)
# ─────────────────────────────────────────────────────────────
build_freetype_bootstrap() {
  local bdir="${DEPS_BUILD_DIR}/freetype-bootstrap"
  local stamp="${INSTALL_DIR}/.stamp_freetype_bootstrap"
  [[ -f "${stamp}" ]] && { echo "[SKIP] freetype-bootstrap already built for ${TARGET_ABI}"; return; }

  echo "==> Building FreeType ${FREETYPE_VERSION} (bootstrap) for ${TARGET_ABI}"
  unpack_archive "${SOURCES_DIR}/freetype-${FREETYPE_VERSION}.tar.gz" "${bdir}"

  pushd "${bdir}" > /dev/null
  ./configure \
    --host="${HOST_TRIPLE}" \
    --prefix="${INSTALL_DIR}" \
    --enable-static \
    --disable-shared \
    --with-zlib="${INSTALL_DIR}" \
    --with-png="${INSTALL_DIR}" \
    --without-harfbuzz \
    --without-brotli \
    --without-bzip2 \
    CC="${CC}" \
    CXX="${CXX}" \
    CFLAGS="${CFLAGS} -I${INSTALL_DIR}/include" \
    LDFLAGS="${LDFLAGS} -L${INSTALL_DIR}/lib" \
    PKG_CONFIG_PATH="${PKG_CONFIG_PATH}"
  make ${MAKEFLAGS}
  make install
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# ICU 4C (trimmed — data/i18n/io only; no layout, no tests)
# We must first build a host ICU for the cross-build step.
# ─────────────────────────────────────────────────────────────
build_icu_host() {
  local bdir="${BUILD_DIR}/icu-host"
  local stamp="${BUILD_DIR}/.stamp_icu_host"
  [[ -f "${stamp}" ]] && { echo "[SKIP] ICU host build already done"; return; }

  echo "==> Building ICU ${ICU_VERSION} (host, for cross-build)"
  unpack_archive "${SOURCES_DIR}/icu4c-${ICU_VERSION}.tgz" "${bdir}"

  pushd "${bdir}/source" > /dev/null
  CFLAGS="-Os" CXXFLAGS="-Os -std=c++17" \
  ./runConfigureICU Linux/gcc \
    --prefix="${BUILD_DIR}/icu-host-install" \
    --disable-tests \
    --disable-samples \
    --disable-icuio \
    --disable-extras \
    --enable-static \
    --disable-shared
  make ${MAKEFLAGS}
  make install
  popd > /dev/null
  touch "${stamp}"
}

build_icu() {
  local bdir="${DEPS_BUILD_DIR}/icu"
  local stamp="${INSTALL_DIR}/.stamp_icu"
  [[ -f "${stamp}" ]] && { echo "[SKIP] ICU already built for ${TARGET_ABI}"; return; }

  echo "==> Building ICU ${ICU_VERSION} for ${TARGET_ABI}"
  unpack_archive "${SOURCES_DIR}/icu4c-${ICU_VERSION}.tgz" "${bdir}"

  pushd "${bdir}/source" > /dev/null
  ./configure \
    --host="${HOST_TRIPLE}" \
    --prefix="${INSTALL_DIR}" \
    --with-cross-build="${BUILD_DIR}/icu-host/source" \
    --enable-static \
    --disable-shared \
    --disable-tests \
    --disable-samples \
    --disable-extras \
    --disable-icuio \
    --disable-layout \
    --disable-layoutex \
    --with-data-packaging=static \
    CC="${CC}" \
    CXX="${CXX}" \
    CFLAGS="${CFLAGS}" \
    CXXFLAGS="${CXXFLAGS}" \
    LDFLAGS="${LDFLAGS}"
  make ${MAKEFLAGS}
  make install
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# Graphite2
# ─────────────────────────────────────────────────────────────
build_graphite2() {
  local bdir="${DEPS_BUILD_DIR}/graphite2"
  local stamp="${INSTALL_DIR}/.stamp_graphite2"
  [[ -f "${stamp}" ]] && { echo "[SKIP] graphite2 already built for ${TARGET_ABI}"; return; }

  echo "==> Building Graphite2 ${GRAPHITE2_VERSION} for ${TARGET_ABI}"
  unpack_archive "${SOURCES_DIR}/graphite2-${GRAPHITE2_VERSION}.tgz" "${bdir}"

  local cmake_bdir="${bdir}/cmake-build"
  mkdir -p "${cmake_bdir}"
  pushd "${cmake_bdir}" > /dev/null
  cmake .. \
    -DCMAKE_TOOLCHAIN_FILE="${TOOLCHAIN_DIR}/android.toolchain.cmake" \
    -DANDROID_ABI="${TARGET_ABI}" \
    -DANDROID_PLATFORM="android-${ANDROID_API}" \
    -DANDROID_NDK="${ANDROID_NDK_HOME}" \
    -DCMAKE_INSTALL_PREFIX="${INSTALL_DIR}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF \
    -DGRAPHITE2_NTRACING=ON \
    -DGRAPHITE2_NSEGCACHE=ON \
    -DGRAPHITE2_NFILEFACE=ON
  make ${MAKEFLAGS}
  make install
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# HarfBuzz (with FreeType + ICU + Graphite2)
# ─────────────────────────────────────────────────────────────
build_harfbuzz() {
  local bdir="${DEPS_BUILD_DIR}/harfbuzz"
  local stamp="${INSTALL_DIR}/.stamp_harfbuzz"
  [[ -f "${stamp}" ]] && { echo "[SKIP] HarfBuzz already built for ${TARGET_ABI}"; return; }

  echo "==> Building HarfBuzz ${HARFBUZZ_VERSION} for ${TARGET_ABI}"
  unpack_archive "${SOURCES_DIR}/harfbuzz-${HARFBUZZ_VERSION}.tar.xz" "${bdir}"

  local cmake_bdir="${bdir}/cmake-build"
  mkdir -p "${cmake_bdir}"
  pushd "${cmake_bdir}" > /dev/null
  cmake .. \
    -DCMAKE_TOOLCHAIN_FILE="${TOOLCHAIN_DIR}/android.toolchain.cmake" \
    -DANDROID_ABI="${TARGET_ABI}" \
    -DANDROID_PLATFORM="android-${ANDROID_API}" \
    -DANDROID_NDK="${ANDROID_NDK_HOME}" \
    -DCMAKE_INSTALL_PREFIX="${INSTALL_DIR}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_PREFIX_PATH="${INSTALL_DIR}" \
    -DHB_HAVE_FREETYPE=ON \
    -DHB_HAVE_ICU=ON \
    -DHB_HAVE_GRAPHITE2=ON \
    -DHB_BUILD_TESTS=OFF \
    -DHB_BUILD_UTILS=OFF \
    -DHB_BUILD_SUBSET=OFF \
    -DCMAKE_C_FLAGS="${CFLAGS} -I${INSTALL_DIR}/include" \
    -DCMAKE_CXX_FLAGS="${CXXFLAGS} -I${INSTALL_DIR}/include" \
    -DCMAKE_EXE_LINKER_FLAGS="${LDFLAGS} -L${INSTALL_DIR}/lib" \
    -DCMAKE_SHARED_LINKER_FLAGS="${LDFLAGS} -L${INSTALL_DIR}/lib"
  make ${MAKEFLAGS}
  make install
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# FreeType 2 (second pass — with HarfBuzz for full shaping)
# ─────────────────────────────────────────────────────────────
build_freetype_full() {
  local bdir="${DEPS_BUILD_DIR}/freetype-full"
  local stamp="${INSTALL_DIR}/.stamp_freetype_full"
  [[ -f "${stamp}" ]] && { echo "[SKIP] freetype-full already built for ${TARGET_ABI}"; return; }

  echo "==> Building FreeType ${FREETYPE_VERSION} (with HarfBuzz) for ${TARGET_ABI}"
  unpack_archive "${SOURCES_DIR}/freetype-${FREETYPE_VERSION}.tar.gz" "${bdir}"

  pushd "${bdir}" > /dev/null
  ./configure \
    --host="${HOST_TRIPLE}" \
    --prefix="${INSTALL_DIR}" \
    --enable-static \
    --disable-shared \
    --with-zlib="${INSTALL_DIR}" \
    --with-png="${INSTALL_DIR}" \
    --with-harfbuzz="${INSTALL_DIR}" \
    --without-brotli \
    --without-bzip2 \
    CC="${CC}" \
    CXX="${CXX}" \
    CFLAGS="${CFLAGS} -I${INSTALL_DIR}/include" \
    CXXFLAGS="${CXXFLAGS} -I${INSTALL_DIR}/include" \
    LDFLAGS="${LDFLAGS} -L${INSTALL_DIR}/lib" \
    PKG_CONFIG_PATH="${PKG_CONFIG_PATH}"
  make ${MAKEFLAGS}
  make install
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# Lua 5.4 (static, POSIX target for Android)
# ─────────────────────────────────────────────────────────────
build_lua() {
  local bdir="${DEPS_BUILD_DIR}/lua"
  local stamp="${INSTALL_DIR}/.stamp_lua"
  [[ -f "${stamp}" ]] && { echo "[SKIP] Lua already built for ${TARGET_ABI}"; return; }

  echo "==> Building Lua ${LUA_VERSION} for ${TARGET_ABI}"
  unpack_archive "${SOURCES_DIR}/lua-${LUA_VERSION}.tar.gz" "${bdir}"

  pushd "${bdir}" > /dev/null
  # Lua Makefile is simple — override CC, AR, RANLIB and build posix target
  make \
    CC="${CC}" \
    AR="${AR} rcu" \
    RANLIB="${RANLIB}" \
    MYCFLAGS="${CFLAGS} -DLUA_USE_POSIX -DLUA_USE_DLOPEN" \
    MYLIBS="-ldl" \
    PLATFORM=linux \
    ${MAKEFLAGS} \
    liblua.a
  # Install manually
  mkdir -p "${INSTALL_DIR}/include" "${INSTALL_DIR}/lib"
  cp src/lua.h src/luaconf.h src/lualib.h src/lauxlib.h src/lua.hpp \
     "${INSTALL_DIR}/include/"
  cp src/liblua.a "${INSTALL_DIR}/lib/"
  # Install pkg-config stub
  mkdir -p "${INSTALL_DIR}/lib/pkgconfig"
  cat > "${INSTALL_DIR}/lib/pkgconfig/lua.pc" <<EOF
prefix=${INSTALL_DIR}
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include

Name: Lua
Description: An extensible scripting language
Version: ${LUA_VERSION}
Requires:
Libs: -L\${libdir} -llua
Cflags: -I\${includedir}
EOF
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# XZ / liblzma
# ─────────────────────────────────────────────────────────────
build_xz() {
  local bdir="${DEPS_BUILD_DIR}/xz"
  local stamp="${INSTALL_DIR}/.stamp_xz"
  [[ -f "${stamp}" ]] && { echo "[SKIP] xz already built for ${TARGET_ABI}"; return; }

  echo "==> Building xz/liblzma ${XZ_VERSION} for ${TARGET_ABI}"
  unpack_archive "${SOURCES_DIR}/xz-${XZ_VERSION}.tar.xz" "${bdir}"

  pushd "${bdir}" > /dev/null
  ./configure \
    --host="${HOST_TRIPLE}" \
    --prefix="${INSTALL_DIR}" \
    --enable-static \
    --disable-shared \
    --disable-xz \
    --disable-xzdec \
    --disable-lzmadec \
    --disable-lzmainfo \
    --disable-scripts \
    --disable-doc \
    CC="${CC}" \
    CFLAGS="${CFLAGS}" \
    AR="${AR}" \
    RANLIB="${RANLIB}"
  make ${MAKEFLAGS}
  make install
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# kpathsea (from TeX Live source tree)
# Built separately so engines can link against it statically.
# ─────────────────────────────────────────────────────────────
build_kpathsea() {
  local tl_src="${SOURCES_DIR}/texlive"
  local bdir="${DEPS_BUILD_DIR}/kpathsea"
  local stamp="${INSTALL_DIR}/.stamp_kpathsea"
  [[ -f "${stamp}" ]] && { echo "[SKIP] kpathsea already built for ${TARGET_ABI}"; return; }
  [[ -d "${tl_src}" ]] || { echo "[ERROR] TeX Live sources not found at ${tl_src}"; return 1; }

  echo "==> Building kpathsea for ${TARGET_ABI}"
  mkdir -p "${bdir}"
  pushd "${bdir}" > /dev/null

  "${tl_src}/texk/kpathsea/configure" \
    --host="${HOST_TRIPLE}" \
    --build="x86_64-linux-gnu" \
    --prefix="${INSTALL_DIR}" \
    --enable-static \
    --disable-shared \
    --disable-native-texlive-build \
    --with-system-zlib \
    CC="${CC}" \
    CXX="${CXX}" \
    CFLAGS="${CFLAGS} -I${INSTALL_DIR}/include" \
    CXXFLAGS="${CXXFLAGS} -I${INSTALL_DIR}/include" \
    LDFLAGS="${LDFLAGS} -L${INSTALL_DIR}/lib" \
    ZLIB_CFLAGS="-I${INSTALL_DIR}/include" \
    ZLIB_LIBS="-L${INSTALL_DIR}/lib -lz"

  make ${MAKEFLAGS}
  make install
  popd > /dev/null
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# Main: build all deps for every target ABI
# ─────────────────────────────────────────────────────────────
main() {
  download_sources

  # Build host ICU once (shared across ABIs)
  build_icu_host

  for target_spec in "${TARGETS[@]}"; do
    setup_target "${target_spec}"
    mkdir -p "${INSTALL_DIR}" "${DEPS_BUILD_DIR}"

    echo ""
    echo "════════════════════════════════════════════════"
    echo "  Building deps for ABI: ${TARGET_ABI}"
    echo "════════════════════════════════════════════════"

    build_zlib
    build_libpng
    build_freetype_bootstrap
    build_icu
    build_graphite2
    build_harfbuzz
    build_freetype_full
    build_lua
    build_xz
    build_kpathsea

    echo "==> All deps built for ${TARGET_ABI}"
  done

  echo ""
  echo "==> All dependency builds complete."
}

main "$@"
