# builddefs-cmake : shared dependencies installation with the target
# (equivalent of install_dependencies.pri)
#
# With DEPENDENCIESCONFIG install or install_recurse, the following targets are created :
#   <target>_install_deps      : installs the project then bundles its shared dependencies
#                                in TARGETDEPLOYDIR with 'remaken bundle'
#   <target>_install_xpcf_deps : same with 'remaken bundleXpcf' (requires XPCF_XML)
#   install_deps / install_xpcf_deps : aggregate targets for all the project targets
#
# Relies on variables defined by remaken_target() in the calling scope.

# Common commands : sets _install_cmd, _bundle_cmd, _common and _dir in the calling scope
macro(_remaken_install_commands target)
    find_program(REMAKEN_EXECUTABLE remaken)
    if(NOT REMAKEN_EXECUTABLE)
        message(WARNING "[remaken] remaken executable not found : ${target} dependencies installation will fail")
        set(REMAKEN_EXECUTABLE remaken)
    endif()

    if(_rk_multi)
        set(_cfg "$<IF:$<CONFIG:Debug>,debug,release>")
        set(_dir "$<IF:$<CONFIG:Debug>,${_rk_targetdeploydir_debug},${_rk_targetdeploydir_release}>")
    else()
        set(_cfg "${_rk_modes}")
        set(_dir "${_rk_targetdeploydir_${_rk_modes}}")
    endif()

    set(_common -c "${_cfg}")
    if(_rk_cppstd)
        list(APPEND _common --cpp-std "${_rk_cppstd}")
    endif()
    list(APPEND _common -b "${REMAKEN_BUILD_TOOLCHAIN}" -o "${REMAKEN_OS}" -a "${REMAKEN_TARGET_ARCH}" -v)
    if(_rk_install_recurse)
        list(APPEND _common --recurse)
    endif()

    set(_install_cmd
        COMMAND "${CMAKE_COMMAND}" --install "${CMAKE_BINARY_DIR}" --config "$<CONFIG>"
        COMMAND "${CMAKE_COMMAND}" -E make_directory "${_dir}")

    # remaken bundle
    if(EXISTS "${_rk_pkgdepfile}")
        set(_bundle_cmd COMMAND "${REMAKEN_EXECUTABLE}" bundle "${_rk_pkgdepfile}" -d "${_dir}" ${_common} -f)
        _remaken_verbose("remaken bundle ${_rk_pkgdepfile} -d ${_dir} ${_common} -f")
    else()
        set(_bundle_cmd
            COMMAND "${CMAKE_COMMAND}" -E echo "Error: call '${target}_install_deps' target without a packagedependencies file"
            COMMAND "${CMAKE_COMMAND}" -E false)
    endif()
endmacro()

function(_remaken_install_dependencies target)
    if(NOT _rk_install)
        return()
    endif()
    _remaken_install_commands(${target})
    add_custom_target(${target}_install_deps
        ${_install_cmd}
        ${_bundle_cmd}
        COMMENT "Installing ${target} and its dependencies in ${_dir}"
        VERBATIM USES_TERMINAL)
    add_dependencies(${target}_install_deps ${target})
    if(NOT TARGET install_deps)
        add_custom_target(install_deps)
    endif()
    add_dependencies(install_deps ${target}_install_deps)

    # remaken bundleXpcf
    if(_rk_xpcf_xml)
        if(NOT EXISTS "${_rk_xpcf_xml}")
            message(FATAL_ERROR "  --> [ERROR] file ${_rk_xpcf_xml} doesn't exist (cf XPCF_XML)")
        endif()
        add_custom_target(${target}_install_xpcf_deps
            ${_install_cmd}
            COMMAND "${REMAKEN_EXECUTABLE}" bundleXpcf -d "${_dir}" ${_common} -f "${_rk_xpcf_xml}"
            COMMENT "Installing ${target} and its xpcf modules dependencies in ${_dir}"
            VERBATIM USES_TERMINAL)
        add_dependencies(${target}_install_xpcf_deps ${target})
        if(NOT TARGET install_xpcf_deps)
            add_custom_target(install_xpcf_deps)
        endif()
        add_dependencies(install_xpcf_deps ${target}_install_xpcf_deps)
    endif()
endfunction()

# INSTALL_AFTER_BUILD      : equivalent of QMAKE_POST_LINK += "make install"
# INSTALL_DEPS_AFTER_BUILD : equivalent of QMAKE_POST_LINK += "make install install_deps"
function(_remaken_install_after_build target with_deps)
    _remaken_install_commands(${target})
    if(NOT with_deps OR NOT _rk_install OR NOT EXISTS "${_rk_pkgdepfile}")
        set(_bundle_cmd)
    endif()
    add_custom_command(TARGET ${target} POST_BUILD
        ${_install_cmd}
        ${_bundle_cmd}
        COMMENT "Installing ${target} in ${_dir}"
        VERBATIM)
endfunction()
