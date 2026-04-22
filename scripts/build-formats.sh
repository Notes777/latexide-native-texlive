#!/usr/bin/env bash
# =============================================================
# build-formats.sh — Generate TeX format files
#
# Generates:
#   pdflatex.fmt
#   xelatex.fmt
#   lualatex.fmt
#
# These formats are generated on the HOST using native binaries
# but will be deployed to Android alongside the engines.
# Formats are architecture-independent (portable binary dumps).
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/env.sh
source "${SCRIPT_DIR}/env.sh"

TL_SRC="${SOURCES_DIR}/texlive"
TEXMF_DIST="${SOURCES_DIR}/texlive-texmf/texmf-dist"
FMT_DIR="${OUTPUT_DIR}/formats"
TEXMF_VAR="${OUTPUT_DIR}/texmf-var"

# ─────────────────────────────────────────────────────────────
# Ensure we have native engine binaries (built for the host)
# We use the arm64 build's install bindir only if native x86_64
# executables were also produced; otherwise we build host TeX.
# In CI we build a host-native pdfTeX/XeTeX/LuaTeX first.
# ─────────────────────────────────────────────────────────────
HOST_BIN="${BUILD_DIR}/host-engines/bin"

build_host_engines_for_formats() {
  local stamp="${BUILD_DIR}/.stamp_host_engines"
  [[ -f "${stamp}" ]] && { echo "[SKIP] Host engines for format generation already built"; return; }
  [[ -d "${TL_SRC}" ]] || { echo "[ERROR] TeX Live sources not at ${TL_SRC}"; exit 1; }

  echo "==> Building host-native engines for format generation"
  local hbdir="${BUILD_DIR}/host-engines-build"
  mkdir -p "${hbdir}" "${HOST_BIN}"

  pushd "${hbdir}" > /dev/null
  "${TL_SRC}/configure" \
    --build="x86_64-linux-gnu" \
    --host="x86_64-linux-gnu" \
    --prefix="${BUILD_DIR}/host-engines" \
    --disable-shared \
    --enable-static \
    --disable-native-texlive-build \
    --without-x \
    --disable-xdvi \
    --disable-dvipdfm-x \
    --disable-dvips \
    --disable-dvipng \
    --disable-dvisvgm \
    --disable-tex4htk \
    --disable-texdoc \
    --disable-tlmgr \
    --disable-texlive \
    --disable-bibtexu \
    --disable-makeindex \
    --enable-pdftex \
    --enable-xetex \
    --enable-luatex \
    --enable-bibtex \
    --enable-synctex \
    CFLAGS="-Os" CXXFLAGS="-Os -std=c++17"

  make ${MAKEFLAGS} -C texk/web2c pdftex xetex luatex bibtex || \
  make ${MAKEFLAGS}

  # Install engine binaries
  for eng in pdftex xetex luatex bibtex; do
    if [[ -f "texk/web2c/${eng}" ]]; then
      install -Dm755 "texk/web2c/${eng}" "${HOST_BIN}/${eng}"
    fi
  done
  popd > /dev/null

  # Create latex symlinks
  ln -sf pdftex "${HOST_BIN}/pdflatex" 2>/dev/null || true
  ln -sf xetex  "${HOST_BIN}/xelatex"  2>/dev/null || true
  ln -sf luatex "${HOST_BIN}/lualatex" 2>/dev/null || true

  touch "${stamp}"
  echo "==> Host engines built in ${HOST_BIN}"
}

# ─────────────────────────────────────────────────────────────
# Download / locate TeX Live texmf-dist
# ─────────────────────────────────────────────────────────────
prepare_texmf() {
  local texmf_stamp="${SOURCES_DIR}/.stamp_texmf"
  [[ -f "${texmf_stamp}" ]] && { echo "[SKIP] texmf-dist already prepared"; return; }

  if [[ -d "${TEXMF_DIST}" ]]; then
    echo "[SKIP] texmf-dist already at ${TEXMF_DIST}"
    touch "${texmf_stamp}"
    return
  fi

  # Try to extract from a local ISO if present
  local iso_path="${REPO_ROOT}/texlive${TEXLIVE_VERSION}-${TEXLIVE_DATE}.iso"
  if [[ -f "${iso_path}" ]]; then
    echo "==> Extracting texmf-dist from ISO"
    mkdir -p "${SOURCES_DIR}/texlive-texmf"
    local mnt
    mnt="$(mktemp -d)"
    sudo mount -o loop,ro "${iso_path}" "${mnt}"
    cp -r "${mnt}/texmf-dist" "${SOURCES_DIR}/texlive-texmf/"
    sudo umount "${mnt}"
    rmdir "${mnt}"
  else
    # Download texmf separately from CTAN
    echo "==> Downloading TeX Live texmf (this is large)"
    local texmf_url="https://mirrors.ctan.org/systems/texlive/tlnet/archive/texmf.tar.xz"
    local texmf_archive="${SOURCES_DIR}/texmf.tar.xz"
    download_verify "${texmf_url}" "${texmf_archive}" "VERIFY_ON_FIRST_RUN"
    mkdir -p "${SOURCES_DIR}/texlive-texmf"
    tar -xJf "${texmf_archive}" -C "${SOURCES_DIR}/texlive-texmf"
  fi

  # Build ls-R database
  if command -v mktexlsr &>/dev/null; then
    mktexlsr "${TEXMF_DIST}"
  else
    find "${TEXMF_DIST}" -name '*.sty' -o -name '*.cls' -o -name '*.tex' | \
      sort > "${TEXMF_DIST}/ls-R" || true
  fi

  touch "${texmf_stamp}"
}

# ─────────────────────────────────────────────────────────────
# Generate one format
# ─────────────────────────────────────────────────────────────
generate_format() {
  local engine="$1"      # e.g. pdftex
  local fmt_name="$2"    # e.g. pdflatex
  local ini_file="$3"    # e.g. latex.ini or pdflatex.ini
  local stamp="${FMT_DIR}/.stamp_${fmt_name}"
  [[ -f "${stamp}" ]] && { echo "[SKIP] ${fmt_name}.fmt already generated"; return; }

  echo "==> Generating ${fmt_name}.fmt with ${engine}"
  mkdir -p "${FMT_DIR}" "${TEXMF_VAR}/web2c/${engine}"

  local engine_bin="${HOST_BIN}/${engine}"
  [[ -x "${engine_bin}" ]] || { echo "[ERROR] ${engine_bin} not found"; exit 1; }

  # Locate ini file in texmf-dist
  local ini_path
  ini_path="$(find "${TEXMF_DIST}" -name "${ini_file}" -type f 2>/dev/null | head -1)"
  if [[ -z "${ini_path}" ]]; then
    echo "[ERROR] Cannot find ${ini_file} in texmf-dist"
    exit 1
  fi

  # Set TEXMFHOME/TEXMFROOT environment
  TEXMFROOT="${SOURCES_DIR}/texlive-texmf" \
  TEXMFHOME="${TEXMF_VAR}" \
  TEXMFVAR="${TEXMF_VAR}" \
  SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH}" \
  "${engine_bin}" \
    -ini \
    -interaction=nonstopmode \
    -output-directory="${FMT_DIR}" \
    -jobname="${fmt_name}" \
    "${ini_path}" < /dev/null

  if [[ -f "${FMT_DIR}/${fmt_name}.fmt" ]]; then
    echo "[OK] ${fmt_name}.fmt generated"
    touch "${stamp}"
  else
    echo "[ERROR] ${fmt_name}.fmt was not generated"
    exit 1
  fi
}

# ─────────────────────────────────────────────────────────────
# Main
# ─────────────────────────────────────────────────────────────
main() {
  mkdir -p "${FMT_DIR}" "${TEXMF_VAR}"

  build_host_engines_for_formats
  prepare_texmf

  generate_format "pdftex"  "pdflatex"  "pdflatex.ini"
  generate_format "xetex"   "xelatex"   "xelatex.ini"
  generate_format "luatex"  "lualatex"  "lualatex.ini"

  echo ""
  echo "==> Format generation complete."
  echo "    Formats: ${FMT_DIR}/"
  ls -lh "${FMT_DIR}"/*.fmt 2>/dev/null || echo "(no .fmt files found)"
}

main "$@"
