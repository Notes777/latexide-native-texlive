# latexide-native-texlive

> **Production-ready Android TeX Live build system** — cross-compiles
> `pdflatex`, `xelatex`, `lualatex`, and `bibtex` for Android
> **arm64-v8a** and **armeabi-v7a** using GitHub Actions only.
> All dependencies are built from source; outputs are fully
> reproducible and deterministic.

---

## Overview

This repository provides a fully automated build pipeline that:

| Output | Description |
|--------|-------------|
| `output/lib/arm64-v8a/libtexengine.so` | JNI shared library for 64-bit ARM Android |
| `output/lib/armeabi-v7a/libtexengine.so` | JNI shared library for 32-bit ARM Android |
| `output/texlive-full.tar.xz` | Complete TeX Live 2026 runtime assets |

The shared library exposes four JNI functions callable from Java/Kotlin:

```java
// Java class: com.texengine.TexEngine
int runPdfLatex(String input, String outDir);
int runXeLatex (String input, String outDir);
int runLuaLatex(String input, String outDir);
int runBibtex  (String auxFile);
```

---

## Architecture

```
latexide-native-texlive/
├── .github/
│   └── workflows/
│       └── build-texlive.yml   ← 4-job CI pipeline
├── scripts/
│   ├── env.sh                  ← Shared environment / helpers
│   ├── build.sh                ← Top-level orchestrator
│   ├── build-deps.sh           ← Cross-compile all dependencies
│   ├── build-engines.sh        ← Cross-compile TeX engines
│   ├── build-formats.sh        ← Generate .fmt files (host)
│   ├── package-assets.sh       ← Pack texlive-full.tar.xz
│   └── verify.sh               ← Post-build verification
├── toolchain/
│   └── android.toolchain.cmake ← Android NDK CMake toolchain
├── jni/
│   ├── texengine.h             ← JNI/engine declarations
│   ├── texengine.c             ← JNI bridge implementation
│   ├── texengine.map           ← Linker version script
│   └── CMakeLists.txt          ← CMake build (optional/IDE)
├── deps/
│   └── versions.txt            ← Pinned dependency versions
├── README.md
└── .gitignore
```

### CI Pipeline

```
┌─────────────────────────────────────────┐
│  Job 1: download-sources                │
│  Downloads all source archives (cached) │
└───────────────────┬─────────────────────┘
                    │
          ┌─────────┴─────────┐
          ▼                   ▼
┌─────────────────┐  ┌─────────────────────┐
│  Job 2: build   │  │  Job 2: build        │
│  (arm64-v8a)    │  │  (armeabi-v7a)       │
│                 │  │                      │
│  build-deps.sh  │  │  build-deps.sh       │
│  build-engines  │  │  build-engines       │
│  link .so       │  │  link .so            │
└────────┬────────┘  └─────────┬────────────┘
         └──────────┬──────────┘
                    ▼
        ┌───────────────────────┐
        │  Job 3: package        │
        │  build-formats.sh      │
        │  package-assets.sh     │
        │  → texlive-full.tar.xz │
        └──────────┬────────────┘
                   ▼
        ┌───────────────────────┐
        │  Job 4: verify         │
        │  verify.sh             │
        │  ELF checks, JNI syms  │
        │  archive integrity     │
        └───────────────────────┘
```

---

## Dependencies

All dependencies are downloaded and cross-compiled from source.
Version pins live in `deps/versions.txt`.

| Library | Version | Purpose |
|---------|---------|---------|
| zlib | 1.3.1 | Compression |
| libpng | 1.6.43 | PNG images (pdfTeX) |
| FreeType 2 | 2.13.3 | Font rendering |
| HarfBuzz | 8.3.0 | Text shaping (XeTeX) |
| ICU 4C | 74.2 | Unicode (XeTeX) |
| Graphite2 | 1.3.14 | Smart fonts (XeTeX) |
| Lua 5.4 | 5.4.7 | Scripting (LuaTeX) |
| XZ / liblzma | 5.6.2 | Compression |
| kpathsea | TeX Live 2026 | TeX file search |

All libraries are compiled as **static archives** (`.a`) and linked
into `libtexengine.so`. The final `.so` depends only on:
- `libc.so` (Android C library)
- `liblog.so` (Android logging)

---

## Reproducibility

The build is fully deterministic. The same source inputs always
produce byte-identical outputs:

| Knob | Value |
|------|-------|
| `SOURCE_DATE_EPOCH` | `1700000000` |
| `tar` | `--sort=name --mtime=@1700000000 --owner=0 --group=0 --numeric-owner --format=posix` |
| `xz` | `-9 --threads=1 --check=crc64` |
| Compiler | Android NDK r26d clang (pinned) |
| File order | All `find` output sorted before processing |
| Timestamps | All staging files `touch -d @1700000000` before archiving |

---

## Build Instructions

### Prerequisites

- Ubuntu 22.04+ (or GitHub Actions `ubuntu-latest`)
- `curl`, `unzip`, `xz-utils`, `rsync`, `cmake`, `autoconf`, `pkg-config`
- Internet access (first run only; subsequent runs use cache)

### Quick start (local)

```bash
git clone https://github.com/Notes777/latexide-native-texlive
cd latexide-native-texlive

# Full build for all ABIs:
bash scripts/build.sh

# Single ABI:
bash scripts/build.sh --abi arm64-v8a

# Skip steps you've already done:
bash scripts/build.sh --skip-deps --abi arm64-v8a

# With verification:
bash scripts/build.sh --verify
```

The first run downloads ~3 GB of sources. Subsequent runs use
the local source cache under `sources/`.

### Step-by-step

```bash
# 1. Build all cross-compiled dependencies
bash scripts/build-deps.sh

# 2. Build TeX engines (pdfTeX, XeTeX, LuaTeX, BibTeX)
bash scripts/build-engines.sh

# 3. Generate .fmt files (host-native engines)
bash scripts/build-formats.sh

# 4. Link libtexengine.so for each ABI
#    (build.sh handles this; see build.sh for the linker invocation)
bash scripts/build.sh --skip-deps --skip-engines --skip-formats --skip-package

# 5. Package texlive-full.tar.xz
bash scripts/package-assets.sh

# 6. Verify
bash scripts/verify.sh
```

### GitHub Actions

Push to `main` or open a pull request.  The workflow automatically:
1. Downloads and caches all source archives
2. Builds arm64-v8a and armeabi-v7a in parallel
3. Generates formats and packages runtime assets
4. Runs verification
5. Uploads `libtexengine-arm64-v8a`, `libtexengine-armeabi-v7a`, and `texlive-full` as artifacts

You can also trigger a manual build via **Actions → Build Android TeX Live Engines → Run workflow**.

---

## Android Integration

### 1. Add the JNI library to your Android project

Copy the `.so` files to your module's `jniLibs`:

```
app/src/main/jniLibs/
  arm64-v8a/libtexengine.so
  armeabi-v7a/libtexengine.so
```

### 2. Extract `texlive-full.tar.xz` on first run

```kotlin
import java.io.File

fun extractTexLive(context: Context) {
    val texLiveDir = File(context.filesDir, "texlive")
    if (texLiveDir.exists()) return   // already extracted

    context.assets.open("texlive-full.tar.xz").use { input ->
        ProcessBuilder("tar", "-xJf", "-", "-C", context.filesDir.absolutePath)
            .redirectInput(ProcessBuilder.Redirect.PIPE)
            .start()
            .also { proc ->
                proc.outputStream.use { input.copyTo(it) }
                proc.waitFor()
            }
    }
}
```

Place `texlive-full.tar.xz` in `app/src/main/assets/`.

### 3. Declare the Java class

```kotlin
package com.texengine

class TexEngine {
    init { System.loadLibrary("texengine") }

    external fun runPdfLatex(input: String, outDir: String): Int
    external fun runXeLatex (input: String, outDir: String): Int
    external fun runLuaLatex(input: String, outDir: String): Int
    external fun runBibtex  (auxFile: String): Int
}
```

### 4. Set `TEXMFROOT` before calling the engine

The engines read `TEXMFROOT` from the process environment via kpathsea.
Set it from JNI before the first engine call:

```c
// In your own JNI initialization code:
#include <stdlib.h>
setenv("TEXMFROOT", "/data/data/com.example/files/texlive/2026", 1);
```

---

## TeX Live Runtime Structure

```
texlive/
└── 2026/
    ├── texmf-dist/          ← TeX/LaTeX packages (read-only)
    │   ├── tex/
    │   ├── fonts/
    │   ├── bibtex/
    │   ├── web2c/
    │   │   └── texmf.cnf    ← Path configuration
    │   └── ls-R             ← File database
    ├── texmf-var/           ← Generated/cached files (writable)
    │   ├── web2c/
    │   │   ├── pdftex/
    │   │   │   └── pdflatex.fmt
    │   │   ├── xetex/
    │   │   │   └── xelatex.fmt
    │   │   └── luatex/
    │   │       └── lualatex.fmt
    │   └── fonts/map/pdftex/updmap/
    │       └── pdftex.map
    ├── texmf-config/        ← User configuration (writable)
    └── texmf-local/         ← Local packages (writable)
```

---

## JNI API Reference

### `runPdfLatex(input: String, outDir: String): Int`

Compiles `input` (absolute path to `.tex` file) with `pdflatex -synctex=1`.
Outputs are written to `outDir`. Returns 0 on success.

### `runXeLatex(input: String, outDir: String): Int`

Compiles `input` with `xelatex -synctex=1`. Unicode and OpenType fonts
supported via ICU + HarfBuzz. Returns 0 on success.

### `runLuaLatex(input: String, outDir: String): Int`

Compiles `input` with `lualatex -synctex=1`. Lua 5.4 scripting available
in `.tex` documents. Returns 0 on success.

### `runBibtex(auxFile: String): Int`

Processes the `.aux` file at `auxFile` (with or without `.aux` extension).
Returns 0 on success.

---

## Security and Isolation

Each engine call forks a child process to:

1. **Isolate global state** — TeX engines carry extensive global/static
   state in kpathsea, synctex, font caches, and memory managers.
   Forking ensures each compilation starts clean.
2. **Prevent crashes from propagating** — a bad `.tex` file that kills
   the engine process does not kill the Android app.
3. **Enable timeout enforcement** — the parent can send SIGKILL to the
   child if compilation exceeds a time limit (not implemented here but
   trivial to add).

---

## Updating Dependencies

Edit `deps/versions.txt` and update the `_URL` and `_SHA256` fields.
The build scripts verify SHA-256 on every download.

To find the correct SHA-256:
```bash
curl -fsSL <url> | sha256sum
```

---

## License

Build scripts and JNI wrapper: **MIT License** — see individual source files.

TeX Live components are licensed under their respective free software
licenses (LPPL, GPLv2, etc.).  See the TeX Live documentation for details.

---

## Contributing

1. Fork the repository
2. Create a feature branch
3. Make changes and verify locally with `bash scripts/verify.sh`
4. Submit a pull request

Please ensure all scripts remain `set -euo pipefail` compliant and
that `SOURCE_DATE_EPOCH` is respected throughout.