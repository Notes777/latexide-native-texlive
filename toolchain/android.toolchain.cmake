# =============================================================
# android.toolchain.cmake — Android NDK cross-compile toolchain
#
# Usage (cmake invocation):
#   cmake -DCMAKE_TOOLCHAIN_FILE=toolchain/android.toolchain.cmake \
#         -DANDROID_ABI=arm64-v8a \
#         -DANDROID_PLATFORM=android-21 \
#         -DANDROID_NDK=/path/to/ndk \
#         ...
# =============================================================

cmake_minimum_required(VERSION 3.16)

# ── Validate required inputs ──────────────────────────────────
if(NOT DEFINED ANDROID_NDK)
  if(DEFINED ENV{ANDROID_NDK_HOME})
    set(ANDROID_NDK "$ENV{ANDROID_NDK_HOME}")
  elseif(DEFINED ENV{ANDROID_NDK})
    set(ANDROID_NDK "$ENV{ANDROID_NDK}")
  else()
    message(FATAL_ERROR "ANDROID_NDK must be set (NDK root directory)")
  endif()
endif()

if(NOT DEFINED ANDROID_ABI)
  set(ANDROID_ABI "arm64-v8a")
  message(STATUS "ANDROID_ABI not set; defaulting to ${ANDROID_ABI}")
endif()

if(NOT DEFINED ANDROID_PLATFORM)
  set(ANDROID_PLATFORM "android-21")
  message(STATUS "ANDROID_PLATFORM not set; defaulting to ${ANDROID_PLATFORM}")
endif()

# Extract API level number
string(REGEX REPLACE "^android-" "" ANDROID_API_LEVEL "${ANDROID_PLATFORM}")

# ── Host detection ────────────────────────────────────────────
if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux")
  set(_NDK_HOST "linux-x86_64")
elseif(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
  set(_NDK_HOST "darwin-x86_64")
elseif(CMAKE_HOST_SYSTEM_NAME STREQUAL "Windows")
  set(_NDK_HOST "windows-x86_64")
  set(_EXE ".exe")
else()
  message(FATAL_ERROR "Unsupported host system: ${CMAKE_HOST_SYSTEM_NAME}")
endif()

set(_TOOLCHAIN_ROOT "${ANDROID_NDK}/toolchains/llvm/prebuilt/${_NDK_HOST}")
set(_SYSROOT         "${_TOOLCHAIN_ROOT}/sysroot")

# ── ABI-specific settings ─────────────────────────────────────
if(ANDROID_ABI STREQUAL "arm64-v8a")
  set(CMAKE_SYSTEM_PROCESSOR "aarch64")
  set(_TOOL_PREFIX   "aarch64-linux-android")
  set(_CLANG_PREFIX  "aarch64-linux-android${ANDROID_API_LEVEL}")
  set(_ABI_FLAGS     "-march=armv8-a")
  set(ANDROID_ARCH   "arm64")

elseif(ANDROID_ABI STREQUAL "armeabi-v7a")
  set(CMAKE_SYSTEM_PROCESSOR "armv7-a")
  set(_TOOL_PREFIX   "arm-linux-androideabi")
  set(_CLANG_PREFIX  "armv7a-linux-androideabi${ANDROID_API_LEVEL}")
  set(_ABI_FLAGS     "-march=armv7-a -mfpu=neon -mthumb")
  set(ANDROID_ARCH   "arm")

elseif(ANDROID_ABI STREQUAL "x86_64")
  set(CMAKE_SYSTEM_PROCESSOR "x86_64")
  set(_TOOL_PREFIX   "x86_64-linux-android")
  set(_CLANG_PREFIX  "x86_64-linux-android${ANDROID_API_LEVEL}")
  set(_ABI_FLAGS     "-m64")
  set(ANDROID_ARCH   "x86_64")

elseif(ANDROID_ABI STREQUAL "x86")
  set(CMAKE_SYSTEM_PROCESSOR "i686")
  set(_TOOL_PREFIX   "i686-linux-android")
  set(_CLANG_PREFIX  "i686-linux-android${ANDROID_API_LEVEL}")
  set(_ABI_FLAGS     "-m32 -mstackrealign")
  set(ANDROID_ARCH   "x86")

else()
  message(FATAL_ERROR "Unsupported ANDROID_ABI: ${ANDROID_ABI}")
endif()

# ── Cross-compilation target ──────────────────────────────────
set(CMAKE_SYSTEM_NAME    "Android")
set(CMAKE_SYSTEM_VERSION "${ANDROID_API_LEVEL}")

# ── Compilers ─────────────────────────────────────────────────
set(CMAKE_C_COMPILER   "${_TOOLCHAIN_ROOT}/bin/${_CLANG_PREFIX}-clang${_EXE}")
set(CMAKE_CXX_COMPILER "${_TOOLCHAIN_ROOT}/bin/${_CLANG_PREFIX}-clang++${_EXE}")
set(CMAKE_ASM_COMPILER "${CMAKE_C_COMPILER}")

set(CMAKE_AR      "${_TOOLCHAIN_ROOT}/bin/llvm-ar${_EXE}"      CACHE FILEPATH "")
set(CMAKE_RANLIB  "${_TOOLCHAIN_ROOT}/bin/llvm-ranlib${_EXE}"  CACHE FILEPATH "")
set(CMAKE_LINKER  "${_TOOLCHAIN_ROOT}/bin/ld.lld${_EXE}"       CACHE FILEPATH "")
set(CMAKE_NM      "${_TOOLCHAIN_ROOT}/bin/llvm-nm${_EXE}"      CACHE FILEPATH "")
set(CMAKE_STRIP   "${_TOOLCHAIN_ROOT}/bin/llvm-strip${_EXE}"   CACHE FILEPATH "")
set(CMAKE_OBJCOPY "${_TOOLCHAIN_ROOT}/bin/llvm-objcopy${_EXE}" CACHE FILEPATH "")

# ── Sysroot ───────────────────────────────────────────────────
set(CMAKE_SYSROOT "${_SYSROOT}")
set(CMAKE_ANDROID_NDK "${ANDROID_NDK}")
set(CMAKE_ANDROID_ARCH_ABI "${ANDROID_ABI}")

# ── Compile / link flags ──────────────────────────────────────
set(_COMMON_FLAGS
  "${_ABI_FLAGS}"
  "-Os"
  "-fPIC"
  "-DANDROID"
  "-D__ANDROID_API__=${ANDROID_API_LEVEL}"
  "-Wno-unused-command-line-argument"
  "--sysroot=${_SYSROOT}"
)
list(JOIN _COMMON_FLAGS " " _COMMON_FLAGS_STR)

set(CMAKE_C_FLAGS_INIT   "${_COMMON_FLAGS_STR}")
set(CMAKE_CXX_FLAGS_INIT "${_COMMON_FLAGS_STR} -std=c++17")
set(CMAKE_EXE_LINKER_FLAGS_INIT    "-fPIC --sysroot=${_SYSROOT}")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-fPIC --sysroot=${_SYSROOT}")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "-fPIC --sysroot=${_SYSROOT}")

# ── Disable host library/include path contamination ───────────
set(CMAKE_FIND_ROOT_PATH
  "${_TOOLCHAIN_ROOT}"
  "${_SYSROOT}"
)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)

# ── pkg-config ────────────────────────────────────────────────
set(ENV{PKG_CONFIG_SYSROOT_DIR} "${_SYSROOT}")

# ── Disable shared libs by default (we want static) ──────────
set(BUILD_SHARED_LIBS OFF CACHE BOOL "")

# ── Misc cmake settings ───────────────────────────────────────
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_SKIP_RPATH TRUE)

message(STATUS "Android toolchain loaded:")
message(STATUS "  NDK:       ${ANDROID_NDK}")
message(STATUS "  ABI:       ${ANDROID_ABI}")
message(STATUS "  API level: ${ANDROID_API_LEVEL}")
message(STATUS "  CC:        ${CMAKE_C_COMPILER}")
message(STATUS "  CXX:       ${CMAKE_CXX_COMPILER}")
