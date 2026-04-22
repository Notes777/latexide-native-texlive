#!/usr/bin/env bash
# =============================================================
# verify.sh — Post-build verification
#
# Checks:
#   1. libtexengine.so exists and has correct architecture
#   2. libtexengine.so only depends on libc / liblog / libdl
#   3. JNI symbols are exported
#   4. texlive-full.tar.xz exists and is non-empty
#   5. All .fmt files present in the archive
#   6. Test compilation (pdflatex / xelatex / lualatex / bibtex)
#      using host-native engines
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/env.sh
source "${SCRIPT_DIR}/env.sh"

PASS=0
FAIL=0

pass() { echo "[PASS] $*"; ((PASS++)) || true; }
fail() { echo "[FAIL] $*" >&2; ((FAIL++)) || true; }
info() { echo "[INFO] $*"; }

# ─────────────────────────────────────────────────────────────
# 1. Check libtexengine.so per ABI
# ─────────────────────────────────────────────────────────────
verify_so() {
  local abi="$1"
  local so="${OUTPUT_DIR}/lib/${abi}/libtexengine.so"

  info "Checking ${so}"

  if [[ ! -f "${so}" ]]; then
    fail "libtexengine.so missing for ${abi}: ${so}"
    return
  fi
  pass "libtexengine.so exists for ${abi}"

  # Check ELF architecture
  local machine
  machine="$(readelf -h "${so}" 2>/dev/null | grep 'Machine:' | awk '{print $2}')"
  case "${abi}" in
    arm64-v8a)
      if [[ "${machine}" == "AArch64" ]]; then
        pass "ELF machine = AArch64 (arm64-v8a)"
      else
        fail "ELF machine mismatch for arm64-v8a: got '${machine}'"
      fi
      ;;
    armeabi-v7a)
      if [[ "${machine}" == "ARM" ]]; then
        pass "ELF machine = ARM (armeabi-v7a)"
      else
        fail "ELF machine mismatch for armeabi-v7a: got '${machine}'"
      fi
      ;;
  esac

  # Check allowed dependencies only
  info "Checking dynamic dependencies of ${so}"
  local allowed_libs=("libc.so" "liblog.so" "libdl.so" "libm.so" "libstdc++.so" "ld-android.so" "libgcc.so" "libunwind.so" "libatomic.so")
  local deps
  deps="$(readelf -d "${so}" 2>/dev/null | grep '(NEEDED)' | sed 's/.*\[\(.*\)\]/\1/')"
  local banned=()
  while IFS= read -r dep; do
    [[ -z "${dep}" ]] && continue
    local ok=0
    for allowed in "${allowed_libs[@]}"; do
      [[ "${dep}" == "${allowed}" ]] && { ok=1; break; }
    done
    [[ "${ok}" -eq 0 ]] && banned+=("${dep}")
  done <<< "${deps}"

  if [[ ${#banned[@]} -eq 0 ]]; then
    pass "No banned library dependencies in ${abi} .so"
  else
    fail "Banned dependencies found in ${abi} .so: ${banned[*]}"
  fi

  # Check JNI symbols
  local jni_syms=("Java_com_texengine_TexEngine_runPdfLatex"
                  "Java_com_texengine_TexEngine_runXeLatex"
                  "Java_com_texengine_TexEngine_runLuaLatex"
                  "Java_com_texengine_TexEngine_runBibtex")
  local nm_out
  nm_out="$(nm -D "${so}" 2>/dev/null | grep ' T ' || true)"
  for sym in "${jni_syms[@]}"; do
    if echo "${nm_out}" | grep -q "${sym}"; then
      pass "JNI symbol exported: ${sym}"
    else
      fail "JNI symbol MISSING: ${sym}"
    fi
  done
}

# ─────────────────────────────────────────────────────────────
# 2. Check texlive-full.tar.xz
# ─────────────────────────────────────────────────────────────
verify_archive() {
  local archive="${OUTPUT_DIR}/texlive-full.tar.xz"
  info "Checking ${archive}"

  if [[ ! -f "${archive}" ]]; then
    fail "texlive-full.tar.xz not found"
    return
  fi
  pass "texlive-full.tar.xz exists"

  local size
  size="$(stat -c %s "${archive}" 2>/dev/null || stat -f %z "${archive}")"
  if [[ "${size}" -gt 1048576 ]]; then
    pass "Archive size looks reasonable (${size} bytes)"
  else
    fail "Archive suspiciously small (${size} bytes)"
  fi

  # Check internal structure
  local required_paths=(
    "texlive/${TEXLIVE_VERSION}/texmf-dist/web2c/texmf.cnf"
    "texlive/${TEXLIVE_VERSION}/texmf-var"
    "texlive/${TEXLIVE_VERSION}/texmf-config"
    "texlive/${TEXLIVE_VERSION}/texmf-local"
  )
  local toc
  toc="$(tar -tJf "${archive}" 2>/dev/null)"
  for path in "${required_paths[@]}"; do
    if echo "${toc}" | grep -q "${path}"; then
      pass "Archive contains: ${path}"
    else
      fail "Archive missing: ${path}"
    fi
  done

  # Check each expected .fmt file individually
  for fmt in pdflatex xelatex lualatex; do
    if echo "${toc}" | grep -qE "${fmt}\.fmt$"; then
      pass "Archive contains: ${fmt}.fmt"
    else
      fail "Archive missing: ${fmt}.fmt"
    fi
  done
}

# ─────────────────────────────────────────────────────────────
# 3. Test compilations (host-native engines, mini .tex files)
# ─────────────────────────────────────────────────────────────
verify_test_compilation() {
  local host_bin="${BUILD_DIR}/host-engines/bin"
  local tmpdir
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "${tmpdir}"' RETURN

  info "Running test compilations in ${tmpdir}"

  # Minimal test document
  cat > "${tmpdir}/test.tex" <<'EOF'
\documentclass{article}
\usepackage{amsmath}
\begin{document}
Hello, \textbf{World}! $E = mc^2$
\end{document}
EOF

  # Minimal BibTeX test
  cat > "${tmpdir}/testbib.tex" <<'EOF'
\documentclass{article}
\begin{document}
\cite{knuth1984}
\bibliography{testbib}
\bibliographystyle{plain}
\end{document}
EOF
  cat > "${tmpdir}/testbib.bib" <<'EOF'
@book{knuth1984,
  author = {Knuth, Donald E.},
  title  = {The {\TeX}book},
  year   = 1984,
  publisher = {Addison-Wesley}
}
EOF

  # pdflatex test
  if [[ -x "${host_bin}/pdflatex" ]]; then
    if TEXMFROOT="${SOURCES_DIR}/texlive-texmf" \
       SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH}" \
       "${host_bin}/pdflatex" \
         -interaction=nonstopmode \
         -output-directory="${tmpdir}" \
         "${tmpdir}/test.tex" &>/dev/null; then
      if [[ -f "${tmpdir}/test.pdf" ]]; then
        pass "pdflatex produced test.pdf"
      else
        fail "pdflatex ran but no PDF produced"
      fi
      if [[ -f "${tmpdir}/test.synctex.gz" ]]; then
        pass "pdflatex produced test.synctex.gz"
      else
        fail "pdflatex: no synctex.gz produced (check --synctex=1)"
      fi
    else
      fail "pdflatex test compilation failed"
    fi
  else
    info "Skipping pdflatex test (binary not found at ${host_bin}/pdflatex)"
  fi

  # xelatex test
  if [[ -x "${host_bin}/xelatex" ]]; then
    if TEXMFROOT="${SOURCES_DIR}/texlive-texmf" \
       SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH}" \
       "${host_bin}/xelatex" \
         -interaction=nonstopmode \
         -output-directory="${tmpdir}" \
         "${tmpdir}/test.tex" &>/dev/null; then
      [[ -f "${tmpdir}/test.pdf" ]] && pass "xelatex produced test.pdf" \
                                    || fail "xelatex: no PDF"
    else
      fail "xelatex test compilation failed"
    fi
  else
    info "Skipping xelatex test (binary not found)"
  fi

  # lualatex test
  if [[ -x "${host_bin}/lualatex" ]]; then
    if TEXMFROOT="${SOURCES_DIR}/texlive-texmf" \
       SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH}" \
       "${host_bin}/lualatex" \
         -interaction=nonstopmode \
         -output-directory="${tmpdir}" \
         "${tmpdir}/test.tex" &>/dev/null; then
      [[ -f "${tmpdir}/test.pdf" ]] && pass "lualatex produced test.pdf" \
                                    || fail "lualatex: no PDF"
    else
      fail "lualatex test compilation failed"
    fi
  else
    info "Skipping lualatex test (binary not found)"
  fi

  # bibtex test
  if [[ -x "${host_bin}/bibtex" ]]; then
    pushd "${tmpdir}" > /dev/null
    if TEXMFROOT="${SOURCES_DIR}/texlive-texmf" \
       SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH}" \
       "${host_bin}/pdflatex" -interaction=nonstopmode testbib.tex &>/dev/null && \
       "${host_bin}/bibtex" testbib &>/dev/null; then
      [[ -f "${tmpdir}/testbib.bbl" ]] && pass "bibtex produced testbib.bbl" \
                                       || fail "bibtex: no .bbl file"
    else
      fail "bibtex test failed"
    fi
    popd > /dev/null
  else
    info "Skipping bibtex test (binary not found)"
  fi
}

# ─────────────────────────────────────────────────────────────
# Main
# ─────────────────────────────────────────────────────────────
main() {
  echo "================================================="
  echo "  Post-Build Verification"
  echo "================================================="

  for target_spec in "${TARGETS[@]}"; do
    setup_target "${target_spec}"
    verify_so "${TARGET_ABI}"
  done

  verify_archive
  verify_test_compilation

  echo ""
  echo "================================================="
  echo "  Results: ${PASS} passed, ${FAIL} failed"
  echo "================================================="

  if [[ "${FAIL}" -gt 0 ]]; then
    echo "[FAIL] Verification failed with ${FAIL} error(s)" >&2
    exit 1
  fi
  echo "[PASS] All verification checks passed"
}

main "$@"
