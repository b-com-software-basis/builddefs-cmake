# builddefs-cmake : helper functions (equivalent of remaken_functions.pri and builddefs_info.pri)

# Print a message only in verbose mode (REMAKEN_VERBOSE option or 'verbose' in DEPENDENCIESCONFIG)
function(_remaken_verbose)
    if(REMAKEN_VERBOSE OR _REMAKEN_VERBOSE)
        string(JOIN " " _msg ${ARGN})
        message(STATUS "${_msg}")
    endif()
endfunction()

# Locate pkg-config (equivalent of checkPkgconfigInstalled)
function(_remaken_check_pkgconfig_installed)
    if(PKG_CONFIG_EXECUTABLE)
        return()
    endif()
    find_program(PKG_CONFIG_EXECUTABLE NAMES pkg-config pkgconf pkg-config.exe)
    if(NOT PKG_CONFIG_EXECUTABLE)
        if(CMAKE_HOST_WIN32)
            message(FATAL_ERROR "pkg-config not found, please install it - for instance with \"choco install pkgconfiglite\"")
        else()
            message(FATAL_ERROR "pkg-config not found, please install it - for instance with \"apt install pkg-config\"")
        endif()
    endif()
endfunction()

# Write a file only when its content changes (avoids useless rebuilds/reconfigures)
function(_remaken_write_if_changed file content)
    if(EXISTS "${file}")
        file(READ "${file}" _old)
        if(_old STREQUAL content)
            return()
        endif()
    endif()
    file(WRITE "${file}" "${content}")
endfunction()

# Platform specific variants of a dependency description file :
# <base>.txt, then <base>-win.txt / -unix.txt / -mac.txt / -linux.txt / -android.txt
function(_remaken_platform_files dir base out)
    set(_files "${dir}/${base}.txt")
    if(WIN32 AND NOT ANDROID)
        list(APPEND _files "${dir}/${base}-win.txt")
    endif()
    if(UNIX)  # common unix platform (mac, linux, android...)
        list(APPEND _files "${dir}/${base}-unix.txt")
    endif()
    if(REMAKEN_OS STREQUAL "mac")
        list(APPEND _files "${dir}/${base}-mac.txt")
    endif()
    if(REMAKEN_OS STREQUAL "linux")
        list(APPEND _files "${dir}/${base}-linux.txt")
    endif()
    if(ANDROID)
        list(APPEND _files "${dir}/${base}-android.txt")
    endif()
    set(${out} "${_files}" PARENT_SCOPE)
endfunction()

# C++ standard used by a target (CXX_STANDARD property, or CMAKE_CXX_STANDARD)
function(_remaken_target_cppstd target out)
    get_target_property(_std ${target} CXX_STANDARD)
    if(NOT _std)
        set(_std "${CMAKE_CXX_STANDARD}")
    endif()
    set(${out} "${_std}" PARENT_SCOPE)
endfunction()

# ---------------------------------------------------------------------------
# builddefs_info target (equivalent of builddefs_info.pri)
# ---------------------------------------------------------------------------
function(_remaken_builddefs_info_init)
    if(TARGET builddefs_info)
        return()
    endif()
    set(_script "${CMAKE_BINARY_DIR}/remaken_builddefs_info.cmake")
    set_property(GLOBAL PROPERTY REMAKEN_BUILDDEFS_INFO_SCRIPT "${_script}")
    _remaken_builddefs_info_write()
    add_custom_target(builddefs_info
        COMMAND "${CMAKE_COMMAND}" -P "${_script}"
        COMMENT "builddefs-cmake options description"
        VERBATIM)
endfunction()

function(_remaken_builddefs_info_add_condition pkgname condition)
    set_property(GLOBAL APPEND PROPERTY REMAKEN_BUILDDEFS_INFO_CONDITIONS
        "       --> define ${condition} (target_compile_definitions) to use ${pkgname} dependency")
    _remaken_builddefs_info_write()
endfunction()

function(_remaken_builddefs_info_write)
    get_property(_script GLOBAL PROPERTY REMAKEN_BUILDDEFS_INFO_SCRIPT)
    if(NOT _script)
        return()
    endif()
    set(_lines
        "----------  builddefs-cmake options description  ----------"
        "FRAMEWORK defines a common package name for several libraries."
        "       --> Often defined as the target name when the package matches the library."
        ""
        "The target type defines how to build the current target"
        "       --> add_library(... STATIC) builds the target as a static library"
        "       --> add_library(... SHARED) builds the target as a shared library"
        "       --> add_library(... MODULE) builds the target as a bundle/plugin"
        ""
        "DEPENDENCIESCONFIG defines how to search and which dependencies to use"
        "       --> [sharedlib | shared] search and use dependencies as shared libraries"
        "       --> [staticlib | static] search and use dependencies as static libraries"
        "       --> [recursive | recurse] search dependencies recursively from other remaken packagedependencies information files"
        "       --> [install] install first level shared dependencies with the target (install_deps target)"
        "       --> [install_recurse] search dependencies recursively (see [recursive]) and install all shared dependencies with the target"
        "       --> [ignore_transitive] do not link static transitive dependencies already embedded in a shared dependency"
        "       --> [externaldeps] use dependencies include paths as system/external include paths"
        "       --> [libgroup] link all the dependencies libraries in one linker group (cyclic static dependencies, ignored on Windows and Apple platforms)"
        "       --> [use_remaken_parser] [EXPERIMENTAL] use dependencies information generated by 'remaken configure'"
        "       --> [verbose] verbose output"
        "")
    get_property(_conds GLOBAL PROPERTY REMAKEN_BUILDDEFS_INFO_CONDITIONS)
    if(_conds)
        list(REMOVE_DUPLICATES _conds)
        list(APPEND _lines "Conditional dependencies defined in packagedependencies information files:" ${_conds} "")
    endif()
    set(_content "")
    foreach(_l IN LISTS _lines)
        string(REPLACE "\\" "\\\\" _l "${_l}")
        string(REPLACE "\"" "\\\"" _l "${_l}")
        string(APPEND _content "message(\"${_l}\")\n")
    endforeach()
    _remaken_write_if_changed("${_script}" "${_content}")
endfunction()
