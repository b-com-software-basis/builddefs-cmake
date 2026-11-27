# builddefs-cmake : platform, toolchain and architecture detection
# (equivalent of remaken_arch_define.pri)
#
# Defines :
#   USERHOMEFOLDER, REMAKENDEPSFOLDER (cache), REMAKEN_OS, REMAKEN_TARGET_ARCH (cache),
#   REMAKEN_BUILD_TOOLCHAIN, REMAKEN_COMPILER_VER, REMAKEN_TARGET_PLATFORM, REMAKEN_FULL_PLATFORM,
#   REMAKEN_CONAN_ARCH, REMAKEN_VCPKG_TRIPLET, LIBPREFIX, LIBEXT, DYNLIBEXT,
#   REMAKEN_BUILD_RULES_FOLDER, REMAKEN_INFO_SUFFIX

set(REMAKEN_BUILD_RULES_FOLDER ".build-rules")
set(REMAKEN_INFO_SUFFIX "remakeninfo.txt")

# ---------------------------------------------------------------------------
# User home folder ($HOME on unix(e)s, $USERPROFILE or $HOMEDRIVE$HOMEPATH on windows)
# The host system is used, which is also correct when cross-compiling (android...)
# ---------------------------------------------------------------------------
if(CMAKE_HOST_WIN32)
    set(USERHOMEFOLDER "$ENV{USERPROFILE}")
    if(USERHOMEFOLDER STREQUAL "")
        set(USERHOMEFOLDER "$ENV{HOMEDRIVE}$ENV{HOMEPATH}")
    endif()
else()
    set(USERHOMEFOLDER "$ENV{HOME}")
endif()
file(TO_CMAKE_PATH "${USERHOMEFOLDER}" USERHOMEFOLDER)

# ---------------------------------------------------------------------------
# Remaken packages root folder
#  1. -DREMAKENDEPSFOLDER=... (cache)
#  2. REMAKEN_PKG_ROOT environment variable
#  3. content of ${USERHOMEFOLDER}/.remaken/.packagespath
#  4. ${USERHOMEFOLDER}/.remaken/packages
# ---------------------------------------------------------------------------
if(NOT REMAKENDEPSFOLDER)
    set(_remaken_deps_root "$ENV{REMAKEN_PKG_ROOT}")
    if(_remaken_deps_root STREQUAL "" AND EXISTS "${USERHOMEFOLDER}/.remaken/.packagespath")
        file(READ "${USERHOMEFOLDER}/.remaken/.packagespath" _remaken_deps_root)
        string(STRIP "${_remaken_deps_root}" _remaken_deps_root)
    endif()
    if(_remaken_deps_root STREQUAL "")
        if(USERHOMEFOLDER STREQUAL "")
            message(FATAL_ERROR "[ERROR] REMAKENDEPSFOLDER dependencies folder is empty. Please check your system environment path (HOME for unix, USERPROFILE for windows)")
        endif()
        set(_remaken_deps_root "${USERHOMEFOLDER}/.remaken/packages")
    endif()
    file(TO_CMAKE_PATH "${_remaken_deps_root}" _remaken_deps_root)
    set(REMAKENDEPSFOLDER "${_remaken_deps_root}" CACHE PATH "Remaken packages root folder")
    message(STATUS "[remaken] REMAKENDEPSFOLDER Dependencies folder is set to ${REMAKENDEPSFOLDER}")
endif()

# ---------------------------------------------------------------------------
# Target OS
# ---------------------------------------------------------------------------
if(ANDROID)
    set(REMAKEN_OS android)
elseif(IOS)
    set(REMAKEN_OS ios)
elseif(APPLE)
    set(REMAKEN_OS mac)
elseif(WIN32)
    set(REMAKEN_OS win)
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(REMAKEN_OS linux)
else()
    set(REMAKEN_OS unix)
endif()

# ---------------------------------------------------------------------------
# Target architecture (can be overloaded with -DREMAKEN_TARGET_ARCH=...)
# ---------------------------------------------------------------------------
if(NOT REMAKEN_TARGET_ARCH)
    set(_remaken_arch x86_64)
    if(ANDROID)
        if(CMAKE_ANDROID_ARCH_ABI)
            set(_remaken_arch "${CMAKE_ANDROID_ARCH_ABI}")
        elseif(ANDROID_ABI)
            set(_remaken_arch "${ANDROID_ABI}")
        endif()
    elseif(CMAKE_SIZEOF_VOID_P EQUAL 4)
        set(_remaken_arch i386)
    elseif(APPLE)
        if(CMAKE_OSX_ARCHITECTURES)
            list(GET CMAKE_OSX_ARCHITECTURES 0 _remaken_osx_arch)
            if(_remaken_osx_arch STREQUAL "arm64")
                set(_remaken_arch arm64)
            endif()
        elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "^(arm64|aarch64)$")
            set(_remaken_arch arm64)
        endif()
    elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "^(arm64|aarch64|ARM64)$")
        set(_remaken_arch arm64)
    endif()
    set(REMAKEN_TARGET_ARCH "${_remaken_arch}" CACHE STRING "Remaken target architecture (x86_64, i386, arm64, android abi...)")
endif()

# conan arch and vcpkg triplet deduced from REMAKEN_TARGET_ARCH
if(REMAKEN_TARGET_ARCH STREQUAL "i386" OR REMAKEN_TARGET_ARCH STREQUAL "x86")
    set(REMAKEN_CONAN_ARCH x86)
    set(_remaken_triplet_arch x86)
elseif(REMAKEN_TARGET_ARCH STREQUAL "arm64" OR REMAKEN_TARGET_ARCH STREQUAL "arm64-v8a")
    set(REMAKEN_CONAN_ARCH armv8)
    set(_remaken_triplet_arch arm64)
elseif(REMAKEN_TARGET_ARCH STREQUAL "armeabi-v7a")
    set(REMAKEN_CONAN_ARCH armv7)
    set(_remaken_triplet_arch arm)
else()
    set(REMAKEN_CONAN_ARCH x86_64)
    set(_remaken_triplet_arch x64)
endif()
if(NOT REMAKEN_VCPKG_TRIPLET)
    if(ANDROID)
        set(REMAKEN_VCPKG_TRIPLET "${_remaken_triplet_arch}-android")
    elseif(APPLE)
        set(REMAKEN_VCPKG_TRIPLET "${_remaken_triplet_arch}-osx")
    elseif(WIN32)
        set(REMAKEN_VCPKG_TRIPLET "${_remaken_triplet_arch}-windows")
    else()
        set(REMAKEN_VCPKG_TRIPLET "${_remaken_triplet_arch}-linux")
    endif()
endif()

# ---------------------------------------------------------------------------
# Build toolchain (gcc, clang, cl-14.3 ...) and target platform
# ---------------------------------------------------------------------------
if(CMAKE_CXX_COMPILER_ID)
    set(_remaken_cc_id "${CMAKE_CXX_COMPILER_ID}")
    set(_remaken_cc "${CMAKE_CXX_COMPILER}")
else()
    set(_remaken_cc_id "${CMAKE_C_COMPILER_ID}")
    set(_remaken_cc "${CMAKE_C_COMPILER}")
endif()

if(MSVC)
    # msvc version : REMAKEN_COMPILER_VER and conan compiler.version for conan 1.x and 2.x
    set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V1 "")
    set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V2 "")
    if(MSVC_VERSION GREATER_EQUAL 1940)      # Visual Studio 2022 17.10+
        set(REMAKEN_COMPILER_VER 14.3)
        set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V1 17)
        set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V2 194)
    elseif(MSVC_VERSION GREATER_EQUAL 1930)  # Visual Studio 2022
        set(REMAKEN_COMPILER_VER 14.3)
        set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V1 17)
        set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V2 193)
    elseif(MSVC_VERSION GREATER_EQUAL 1920)  # Visual Studio 2019 (version kept to 14.1 as in builddefs-qmake)
        set(REMAKEN_COMPILER_VER 14.1)
        set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V1 16)
        set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V2 192)
    elseif(MSVC_VERSION GREATER_EQUAL 1910)  # Visual Studio 2017
        set(REMAKEN_COMPILER_VER 14.1)
        set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V1 15)
        set(REMAKEN_CONAN_WIN_COMPILER_VERSION_V2 191)
    elseif(MSVC_VERSION GREATER_EQUAL 1900)  # Visual Studio 2015
        set(REMAKEN_COMPILER_VER 14.0)
    elseif(MSVC_VERSION GREATER_EQUAL 1800)
        set(REMAKEN_COMPILER_VER 12.0)
    elseif(MSVC_VERSION GREATER_EQUAL 1700)
        set(REMAKEN_COMPILER_VER 11.0)
    elseif(MSVC_VERSION GREATER_EQUAL 1600)
        set(REMAKEN_COMPILER_VER 10.0)
    else()
        set(REMAKEN_COMPILER_VER 9.0)
    endif()
    # note : when icl/clang-cl is used with msvc, the most important is the msvc compiler version!
    get_filename_component(_remaken_cc_name "${_remaken_cc}" NAME_WE)
    string(TOLOWER "${_remaken_cc_name}" _remaken_cc_name)
    set(_remaken_toolchain "${_remaken_cc_name}-${REMAKEN_COMPILER_VER}")
elseif(_remaken_cc_id STREQUAL "GNU")
    set(_remaken_toolchain gcc)
elseif(_remaken_cc_id MATCHES "Clang")
    set(_remaken_toolchain clang)
else()
    get_filename_component(_remaken_toolchain "${_remaken_cc}" NAME_WE)
endif()

if(NOT REMAKEN_BUILD_TOOLCHAIN)
    set(REMAKEN_BUILD_TOOLCHAIN "${_remaken_toolchain}")
endif()
if(NOT REMAKEN_TARGET_PLATFORM)
    set(REMAKEN_TARGET_PLATFORM "${REMAKEN_OS}-${REMAKEN_BUILD_TOOLCHAIN}")
endif()
set(REMAKEN_FULL_PLATFORM "${REMAKEN_TARGET_PLATFORM}-${REMAKEN_TARGET_ARCH}")

# ---------------------------------------------------------------------------
# Library naming
# ---------------------------------------------------------------------------
if(WIN32)
    set(LIBPREFIX "")
    set(DYNLIBEXT dll)
    set(LIBEXT lib)
elseif(APPLE)
    set(LIBPREFIX lib)
    set(DYNLIBEXT dylib)
    set(LIBEXT a)
else()
    set(LIBPREFIX lib)
    set(DYNLIBEXT so)
    set(LIBEXT a)
endif()

if(NOT _REMAKEN_ARCH_REPORTED)
    set(_REMAKEN_ARCH_REPORTED TRUE)
    message(STATUS "[remaken] Target platform : ${REMAKEN_TARGET_PLATFORM} - arch : ${REMAKEN_TARGET_ARCH}")
endif()

# ---------------------------------------------------------------------------
# Conan major version (detected lazily, only when conan dependencies are used)
# ---------------------------------------------------------------------------
function(_remaken_conan_major_version out)
    if(NOT DEFINED REMAKEN_CONAN_MAJOR_VERSION)
        find_program(REMAKEN_CONAN_EXECUTABLE conan)
        if(NOT REMAKEN_CONAN_EXECUTABLE)
            message(FATAL_ERROR "[remaken] conan dependencies are declared but conan executable was not found")
        endif()
        execute_process(COMMAND "${REMAKEN_CONAN_EXECUTABLE}" --version
            OUTPUT_VARIABLE _out ERROR_QUIET OUTPUT_STRIP_TRAILING_WHITESPACE)
        set(_major 1)
        if(_out MATCHES "([0-9]+)\\.[0-9]+\\.[0-9]+")
            set(_major "${CMAKE_MATCH_1}")
        endif()
        message(STATUS "[remaken] Conan version detected : ${_out} - (major version = ${_major})")
        set(REMAKEN_CONAN_MAJOR_VERSION "${_major}" CACHE INTERNAL "conan major version")
    endif()
    set(${out} "${REMAKEN_CONAN_MAJOR_VERSION}" PARENT_SCOPE)
endfunction()
