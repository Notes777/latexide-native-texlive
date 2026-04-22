# =============================================================
# jni/CMakeLists.txt — CMake build for libtexengine.so
#
# This file is provided for IDE integration / direct cmake use.
# The CI workflow uses the shell scripts (build.sh) which invoke
# the compiler directly.  Both paths produce identical output.
#
# Usage:
#   cmake -B build/jni \
#     -DCMAKE_TOOLCHAIN_FILE=toolchain/android.toolchain.cmake \
#     -DANDROID_ABI=arm64-v8a \
#     -DANDROID_PLATFORM=android-21 \
#     -DANDROID_NDK=$ANDROID_NDK_HOME \
#     -DDEPS_INSTALL_DIR=deps/install/arm64-v8a \
#     jni/
#   cmake --build build/jni
# =============================================================
cmake_minimum_required(VERSION 3.16)
project(texengine C)

# ── Input variables ───────────────────────────────────────────
if(NOT DEFINED DEPS_INSTALL_DIR)
  message(FATAL_ERROR "DEPS_INSTALL_DIR must point to deps/install/<abi>")
endif()

set(ENGINES_LIB_DIR "${DEPS_INSTALL_DIR}/lib/engines")
set(DEPS_LIB_DIR    "${DEPS_INSTALL_DIR}/lib")
set(DEPS_INC_DIR    "${DEPS_INSTALL_DIR}/include")

# ── Source files ─────────────────────────────────────────────
add_library(texengine SHARED
  texengine.c
)

target_include_directories(texengine PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${DEPS_INC_DIR}"
)

# ── Engine static archives ────────────────────────────────────
# Each engine archive contains the engine's object files with
# main() renamed to <engine>_main() via llvm-objcopy.
foreach(ENG pdftex xetex luatex bibtex)
  set(_LIB "${ENGINES_LIB_DIR}/lib${ENG}.a")
  if(EXISTS "${_LIB}")
    target_link_libraries(texengine PRIVATE "${_LIB}")
  else()
    message(WARNING "Engine library not found: ${_LIB}")
  endif()
endforeach()

# ── Dependency static archives (order matters) ────────────────
foreach(DEP
    harfbuzz-icu harfbuzz
    freetype graphite2
    icui18n icuuc icudata
    png16 lua lzma z
)
  set(_LIB "${DEPS_LIB_DIR}/lib${DEP}.a")
  if(EXISTS "${_LIB}")
    target_link_libraries(texengine PRIVATE "${_LIB}")
  else()
    # Some library names vary; try pkg-config
    find_package(PkgConfig QUIET)
    if(PkgConfig_FOUND)
      pkg_check_modules(PC_${DEP} ${DEP})
      if(PC_${DEP}_FOUND)
        target_link_libraries(texengine PRIVATE ${PC_${DEP}_STATIC_LIBRARIES})
      else()
        message(WARNING "Dependency library not found: lib${DEP}.a")
      endif()
    endif()
  endif()
endforeach()

# ── Android system libraries ──────────────────────────────────
find_library(android_log_lib log)
if(android_log_lib)
  target_link_libraries(texengine PRIVATE "${android_log_lib}")
endif()

# ── Version script (symbol visibility) ────────────────────────
set(_VERSION_SCRIPT "${CMAKE_CURRENT_SOURCE_DIR}/texengine.map")
if(EXISTS "${_VERSION_SCRIPT}")
  target_link_options(texengine PRIVATE
    "-Wl,--version-script,${_VERSION_SCRIPT}"
  )
endif()

# ── Soname ────────────────────────────────────────────────────
set_target_properties(texengine PROPERTIES
  OUTPUT_NAME     "texengine"
  SOVERSION       1
  VERSION         1.0.0
  POSITION_INDEPENDENT_CODE ON
)

# ── Install ───────────────────────────────────────────────────
install(TARGETS texengine
  LIBRARY DESTINATION "lib/${ANDROID_ABI}"
)
