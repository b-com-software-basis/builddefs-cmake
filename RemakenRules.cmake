# builddefs-cmake : CMake port of the builddefs-qmake rules
#
# Entry point of the remaken CMake rules. Include it AFTER project() :
#
#   cmake_minimum_required(VERSION 3.16)
#   project(mylib VERSION 1.0.0 LANGUAGES CXX)
#   include(findremakenrules.cmake)   # or list(APPEND CMAKE_MODULE_PATH <rules dir>)
#   include(RemakenRules)
#   add_library(mylib SHARED ...)
#   remaken_target(mylib FRAMEWORK mylib DEPENDENCIESCONFIG shared recurse)
#
# Equivalent of templatelibconfig.pri / templateappconfig.pri / templatelibbundle.pri inclusion :
# the template is deduced from the CMake target type (STATIC/SHARED/MODULE library or EXECUTABLE).

cmake_minimum_required(VERSION 3.16)
include_guard(DIRECTORY)

if(NOT CMAKE_CXX_COMPILER_ID AND NOT CMAKE_C_COMPILER_ID)
    message(FATAL_ERROR "[remaken] RemakenRules must be included after project() : no compiler detected yet.")
endif()

set(REMAKEN_RULES_CMAKE_DIR "${CMAKE_CURRENT_LIST_DIR}" CACHE INTERNAL "builddefs-cmake rules folder")

option(REMAKEN_VERBOSE "Verbose output from builddefs-cmake rules (equivalent of CONFIG += verbose)" OFF)
set(REMAKEN_CONAN_EXTRA_ARGS "" CACHE STRING "Extra arguments given to 'conan install' (for instance -nr, or -pr:h <profile>)")

# Single configuration generators : define a default build type, as qmake builds release by default
get_property(_remaken_multi_config GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(NOT _remaken_multi_config AND NOT CMAKE_BUILD_TYPE)
    message(STATUS "[remaken] CMAKE_BUILD_TYPE is not set : defaulting to Release")
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type (Debug, Release, RelWithDebInfo, MinSizeRel)" FORCE)
endif()

# Release optimization level : CMake defaults to -O3 for GCC/Clang, qmake uses -O2.
# Align on qmake (smaller binaries, same behaviour as qmake-built packages).
option(REMAKEN_RELEASE_O2 "Use -O2 instead of CMake default -O3 for Release builds with GCC/Clang (as qmake)" ON)
if(REMAKEN_RELEASE_O2)
    foreach(_remaken_lang C CXX)
        if(CMAKE_${_remaken_lang}_COMPILER_ID MATCHES "GNU|Clang"
           AND NOT CMAKE_${_remaken_lang}_COMPILER_FRONTEND_VARIANT STREQUAL "MSVC")
            string(REPLACE "-O3" "-O2" CMAKE_${_remaken_lang}_FLAGS_RELEASE "${CMAKE_${_remaken_lang}_FLAGS_RELEASE}")
        endif()
    endforeach()
endif()

# remaken_target(... INSTALL_AFTER_BUILD|INSTALL_DEPS_AFTER_BUILD) : install after each link
# (qmake projects run 'make install [install_deps]' on unix)
# ON by default on unix only, as in the qmake projects
if(UNIX)
    set(_remaken_install_after_build_default ON)
else()
    set(_remaken_install_after_build_default OFF)
endif()
option(REMAKEN_INSTALL_AFTER_BUILD "Honor INSTALL_AFTER_BUILD / INSTALL_DEPS_AFTER_BUILD in remaken_target() : install the project after each link" ${_remaken_install_after_build_default})

# qmake default CONFIG += warn_on (-Wall -Wextra, /W3 with MSVC)
option(REMAKEN_WARN_ON "Add the qmake warn_on flags (-Wall -Wextra, /W3) to remaken targets" ON)

# Strip installed binaries in Release/MinSizeRel (qmake strips targets on 'make install')
option(REMAKEN_STRIP_RELEASE "Strip installed executables and shared libraries in Release/MinSizeRel (as qmake)" ON)

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_BINARY_DIR)
    message(WARNING "[remaken] Bad practice : build folder must be different from project folder !")
endif()

include("${CMAKE_CURRENT_LIST_DIR}/remaken_functions.cmake")
include("${CMAKE_CURRENT_LIST_DIR}/remaken_arch_define.cmake")
include("${CMAKE_CURRENT_LIST_DIR}/remaken_packagedependencies.cmake")
include("${CMAKE_CURRENT_LIST_DIR}/remaken_packagedependencies_parser.cmake")
include("${CMAKE_CURRENT_LIST_DIR}/remaken_install_dependencies.cmake")
include("${CMAKE_CURRENT_LIST_DIR}/remaken_target.cmake")
include("${CMAKE_CURRENT_LIST_DIR}/remaken_cuda.cmake")

_remaken_builddefs_info_init()
