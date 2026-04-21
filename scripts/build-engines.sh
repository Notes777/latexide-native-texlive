#!/usr/bin/env bash
# =============================================================
# build-engines.sh — Cross-compile TeX engines for Android
#
# Engines built:
#   pdfTeX  (pdflatex)
#   XeTeX   (xelatex)  — requires ICU + HarfBuzz + FreeType
#   LuaTeX  (lualatex) — requires Lua 5.4
#   BibTeX
#
# Strategy:
#   1. Build WEB/CWEB host tools (tangle, weave, ctangle, cweave)
#      on the host so they can be used during cross-build.
#   2. Configure TeX Live's texk/ subtree for each target ABI.
#   3. Each engine's main() is renamed to <name>_main() so it can
#      be linked into libtexengine.so without symbol collision.
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/env.sh
source "${SCRIPT_DIR}/env.sh"

TL_SRC="${SOURCES_DIR}/texlive"

# ─────────────────────────────────────────────────────────────
# Phase 1 — Build host tools (once, for all ABIs)
# ─────────────────────────────────────────────────────────────
build_host_tools() {
  local stamp="${BUILD_DIR}/.stamp_host_tools"
  [[ -f "${stamp}" ]] && { echo "[SKIP] Host tools already built"; return; }
  [[ -d "${TL_SRC}" ]] || { echo "[ERROR] TeX Live sources not at ${TL_SRC}"; exit 1; }

  echo "==> Building host WEB/CWEB tools"
  local hbdir="${BUILD_DIR}/host-tools"
  mkdir -p "${hbdir}"
  pushd "${hbdir}" > /dev/null

  # Configure TeX Live for the host — only build the tools we need
  "${TL_SRC}/configure" \
    --build="x86_64-linux-gnu" \
    --host="x86_64-linux-gnu" \
    --prefix="${BUILD_DIR}/host-tools-install" \
    --disable-all-pkgs \
    --enable-web2c \
    --disable-pdftex \
    --disable-xetex \
    --disable-luatex \
    --disable-bibtex \
    --disable-native-texlive-build \
    --without-x \
    CFLAGS="-Os" CXXFLAGS="-Os"

  make ${MAKEFLAGS} -C texk/web2c tangle weave ctangle cweave || \
  make ${MAKEFLAGS} -C texk/web2c web2c

  # Install tangle/weave to a known location
  install -Dm755 texk/web2c/tangle  "${BUILD_DIR}/host-tools-install/bin/tangle"
  install -Dm755 texk/web2c/weave   "${BUILD_DIR}/host-tools-install/bin/weave"
  if [[ -f texk/web2c/ctangle ]]; then
    install -Dm755 texk/web2c/ctangle "${BUILD_DIR}/host-tools-install/bin/ctangle"
    install -Dm755 texk/web2c/cweave  "${BUILD_DIR}/host-tools-install/bin/cweave"
  fi

  popd > /dev/null
  touch "${stamp}"
  echo "==> Host tools installed to ${BUILD_DIR}/host-tools-install/bin"
}

# ─────────────────────────────────────────────────────────────
# Helper: rename main() → <engine>_main() in a C source file
# ─────────────────────────────────────────────────────────────
rename_main() {
  local file="$1"
  local new_name="$2"
  if grep -q "^int main(" "${file}" 2>/dev/null; then
    sed -i "s/^int main(/${new_name}(/" "${file}"
    echo "[PATCH] Renamed main -> ${new_name} in ${file}"
  fi
}

# ─────────────────────────────────────────────────────────────
# Phase 2 — Cross-compile engines for one ABI
# ─────────────────────────────────────────────────────────────
build_engines_for_abi() {
  local bdir="${ENGINES_BUILD_DIR}"
  mkdir -p "${bdir}"

  echo ""
  echo "════════════════════════════════════════════════"
  echo "  Building TeX engines for ABI: ${TARGET_ABI}"
  echo "════════════════════════════════════════════════"

  # Common cross-compile configure flags
  local CROSS_CFG=(
    "--build=x86_64-linux-gnu"
    "--host=${HOST_TRIPLE}"
    "--prefix=${INSTALL_DIR}"
    "--disable-shared"
    "--enable-static"
    "--disable-native-texlive-build"
    "--without-x"
    "--disable-xdvi"
    "--disable-dvipdfm-x"
    "--disable-dvips"
    "--disable-dvipng"
    "--disable-dvisvgm"
    "--disable-tex4htk"
    "--disable-texdoc"
    "--disable-tlmgr"
    "--disable-texlive"
    "--disable-bibtexu"
    "--disable-makeindex"
    "--disable-ps2pk"
    "--disable-gsftopk"
    "--disable-ttf2pk2"
    "--disable-t1utils"
    "--disable-lacheck"
    "--disable-chktex"
    "--disable-gregorio"
    "--enable-pdftex"
    "--enable-xetex"
    "--enable-luatex"
    "--enable-bibtex"
    "--enable-synctex"
    "--with-system-zlib"
    "--with-system-libpng"
    "--with-system-freetype2"
    "--with-system-harfbuzz"
    "--with-system-icu"
    "--with-system-graphite2"
    "--with-system-lua53"
    "--with-system-xz"
  )

  local HOST_TOOL_PATH="${BUILD_DIR}/host-tools-install/bin"

  pushd "${bdir}" > /dev/null

  TANGLE="${HOST_TOOL_PATH}/tangle" \
  WEAVE="${HOST_TOOL_PATH}/weave" \
  CTANGLE="${HOST_TOOL_PATH}/ctangle" \
  CWEAVE="${HOST_TOOL_PATH}/cweave" \
  CC="${CC}" \
  CXX="${CXX}" \
  AR="${AR}" \
  RANLIB="${RANLIB}" \
  NM="${NM}" \
  STRIP="${STRIP}" \
  CFLAGS="${CFLAGS} -I${INSTALL_DIR}/include" \
  CXXFLAGS="${CXXFLAGS} -I${INSTALL_DIR}/include" \
  LDFLAGS="${LDFLAGS} -L${INSTALL_DIR}/lib" \
  ZLIB_CFLAGS="-I${INSTALL_DIR}/include" \
  ZLIB_LIBS="-L${INSTALL_DIR}/lib -lz" \
  LIBPNG_CFLAGS="-I${INSTALL_DIR}/include" \
  LIBPNG_LIBS="-L${INSTALL_DIR}/lib -lpng16 -lz -lm" \
  FREETYPE2_CFLAGS="$(pkg_flags freetype2)" \
  FREETYPE2_LIBS="$(pkg_libs freetype2)" \
  HARFBUZZ_CFLAGS="$(pkg_flags harfbuzz)" \
  HARFBUZZ_LIBS="$(pkg_libs harfbuzz)" \
  HARFBUZZ_ICU_CFLAGS="$(pkg_flags harfbuzz-icu)" \
  HARFBUZZ_ICU_LIBS="$(pkg_libs harfbuzz-icu)" \
  ICU_CFLAGS="$(pkg_flags icu-uc icu-i18n)" \
  ICU_LIBS="$(pkg_libs icu-uc icu-i18n)" \
  GRAPHITE2_CFLAGS="$(pkg_flags graphite2)" \
  GRAPHITE2_LIBS="$(pkg_libs graphite2)" \
  LUA53_CFLAGS="-I${INSTALL_DIR}/include" \
  LUA53_LIBS="-L${INSTALL_DIR}/lib -llua" \
  LIBLZMA_CFLAGS="-I${INSTALL_DIR}/include" \
  LIBLZMA_LIBS="-L${INSTALL_DIR}/lib -llzma" \
    "${TL_SRC}/configure" "${CROSS_CFG[@]}"

  make ${MAKEFLAGS}
  popd > /dev/null

  echo "==> Engines built for ${TARGET_ABI}"
}

# Helper: pkg-config wrapper using our install dir
pkg_flags() { PKG_CONFIG_PATH="${PKG_CONFIG_PATH}" pkg-config --cflags "$@" 2>/dev/null || echo "-I${INSTALL_DIR}/include"; }
pkg_libs()  { PKG_CONFIG_PATH="${PKG_CONFIG_PATH}" pkg-config --libs   "$@" 2>/dev/null || echo "-L${INSTALL_DIR}/lib"; }

# ─────────────────────────────────────────────────────────────
# Phase 3 — Extract engine objects and create per-engine archives
# ─────────────────────────────────────────────────────────────
package_engine_libs() {
  local bdir="${ENGINES_BUILD_DIR}"
  local libdir="${INSTALL_DIR}/lib/engines"
  mkdir -p "${libdir}"

  echo "==> Packaging engine static libraries for ${TARGET_ABI}"

  # Locate generated C files for each engine after web2c translation
  # TeX Live build places engine binaries in texk/web2c/
  local w2c_dir="${bdir}/texk/web2c"

  # For each engine, create a static archive that includes:
  #   - the engine object files (compiled with renamed main)
  #   - synctex
  _package_one_engine "pdftex"  "pdftex_main"  "${w2c_dir}"
  _package_one_engine "xetex"   "xetex_main"   "${w2c_dir}"
  _package_one_engine "luatex"  "luatex_main"  "${w2c_dir}"
  _package_one_engine "bibtex"  "bibtex_main"  "${w2c_dir}"

  echo "==> Engine libraries packaged for ${TARGET_ABI}"
}

_package_one_engine() {
  local name="$1"
  local main_sym="$2"
  local w2c_dir="$3"
  local libdir="${INSTALL_DIR}/lib/engines"
  local stamp="${libdir}/.stamp_${name}"
  [[ -f "${stamp}" ]] && { echo "[SKIP] ${name} library already packaged"; return; }

  local edir="${w2c_dir}/${name}dir"
  if [[ ! -d "${edir}" ]]; then
    # Some engines use different directory names
    case "${name}" in
      pdftex)  edir="${w2c_dir}/pdftexdir" ;;
      xetex)   edir="${w2c_dir}/xetexdir"  ;;
      luatex)  edir="${w2c_dir}/luatexdir" ;;
      bibtex)  edir="${w2c_dir}"           ;;
    esac
  fi

  echo "==> Packaging ${name} (${main_sym}) from ${edir}"

  # Collect object files for this engine
  local obj_list=()
  if [[ -d "${edir}" ]]; then
    while IFS= read -r -d '' obj; do
      obj_list+=("${obj}")
    done < <(find "${edir}" -name '*.o' -print0 2>/dev/null)
  fi

  # Also collect web2c-level objects that belong to this engine
  while IFS= read -r -d '' obj; do
    local base
    base="$(basename "${obj}" .o)"
    case "${name}" in
      pdftex) [[ "${base}" == pdftex* || "${base}" == pdf* ]] && obj_list+=("${obj}") ;;
      xetex)  [[ "${base}" == xetex*  || "${base}" == xe*  ]] && obj_list+=("${obj}") ;;
      luatex) [[ "${base}" == luatex* || "${base}" == lua* ]] && obj_list+=("${obj}") ;;
      bibtex) [[ "${base}" == bibtex* || "${base}" == bib* ]] && obj_list+=("${obj}") ;;
    esac
  done < <(find "${w2c_dir}" -maxdepth 1 -name '*.o' -print0 2>/dev/null)

  if [[ ${#obj_list[@]} -eq 0 ]]; then
    echo "[WARN] No objects found for ${name}; skipping"
    return
  fi

  # Patch main() symbol in each object file
  local patched_dir="${DEPS_BUILD_DIR}/${name}-patched"
  mkdir -p "${patched_dir}"
  local patched_objs=()
  for obj in "${obj_list[@]}"; do
    local base
    base="$(basename "${obj}")"
    local dest="${patched_dir}/${base}"
    cp "${obj}" "${dest}"
    # Rename main -> <engine>_main using objcopy
    local objcopy="${TOOLCHAIN}/bin/llvm-objcopy"
    if "${objcopy}" --redefine-sym main="${main_sym}" "${dest}" 2>/dev/null; then
      echo "  [PATCH] Renamed main->${main_sym} in ${base}"
    fi
    patched_objs+=("${dest}")
  done

  # Create static archive
  local archive="${libdir}/lib${name}.a"
  "${AR}" rcs "${archive}" "${patched_objs[@]}"
  "${RANLIB}" "${archive}"
  echo "  [OK] ${archive}"
  touch "${stamp}"
}

# ─────────────────────────────────────────────────────────────
# Copy engine binaries to output (for format generation)
# ─────────────────────────────────────────────────────────────
install_engine_binaries() {
  local w2c_dir="${ENGINES_BUILD_DIR}/texk/web2c"
  local bindir="${INSTALL_DIR}/bin"
  mkdir -p "${bindir}"

  for engine in pdftex xetex luatex bibtex; do
    if [[ -f "${w2c_dir}/${engine}" ]]; then
      install -Dm755 "${w2c_dir}/${engine}" "${bindir}/${engine}"
      echo "[INSTALL] ${engine} -> ${bindir}/${engine}"
    fi
  done
  # Symlinks for latex variants
  for link in pdflatex xelatex lualatex; do
    local target
    case "${link}" in
      pdflatex) target="pdftex" ;;
      xelatex)  target="xetex"  ;;
      lualatex) target="luatex" ;;
    esac
    ln -sf "${target}" "${bindir}/${link}" 2>/dev/null || true
  done
}

# ─────────────────────────────────────────────────────────────
# Main
# ─────────────────────────────────────────────────────────────
main() {
  [[ -d "${TL_SRC}" ]] || {
    echo "[ERROR] TeX Live sources not found at ${TL_SRC}"
    echo "        Run download-texlive.sh first."
    exit 1
  }

  # Phase 1: host tools (architecture-independent)
  build_host_tools

  # Phase 2+3: engines per ABI
  for target_spec in "${TARGETS[@]}"; do
    setup_target "${target_spec}"
    build_engines_for_abi
    package_engine_libs
    install_engine_binaries
  done

  echo ""
  echo "==> All engine builds complete."
}

main "$@"
