# builddefs-cmake : remaken_target()
# (equivalent of templatelibconfig.pri, templateappconfig.pri, templatelibbundle.pri,
#  remaken_installpath_define.pri, remaken_manifest.prf and packagedependencies.pri)
#
# remaken_target(<target>
#     [FRAMEWORK <name>]              # package name - mandatory for libraries, defaults to <target> for applications
#     [VERSION <version>]             # defaults to PROJECT_VERSION
#     [INSTALLSUBDIR <dir>]           # optional - not recommended
#     [PROJECTDEPLOYDIR <dir>]        # defaults to ${REMAKENDEPSFOLDER}/${REMAKEN_TARGET_PLATFORM}/[INSTALLSUBDIR/]${FRAMEWORK}/${VERSION}
#     [TARGETDEPLOYDIR <dir>]         # defaults to ${PROJECTDEPLOYDIR}/(lib|bin)/${REMAKEN_TARGET_ARCH}/<linkmode>/<debug|release>
#     [DEPENDENCIESCONFIG <flags>...] # shared|sharedlib static|staticlib recurse|recursive install install_recurse
#                                     # ignore_transitive externaldeps libgroup use_remaken_parser verbose
#     [USE_STATIC_WINRT]              # windows : use the static C runtime (/MT)
#     [INTERFACES <files>...]         # headers installed in ${PROJECTDEPLOYDIR}/interfaces
#     [XPCF_XML <file>]               # xpcf configuration used by the <target>_install_xpcf_deps target
#     [PKGCONFIG_TEMPLATE <file>]     # .pc template (defaults to remaken-<target>.pc.in, bcom-<target>.pc.in or the rules template)
#     [REMOVE_LIBS <libs>...]         # libraries removed from the dependencies link flags (qmake LIBS -= -lfoo)
#     [INSTALL_AFTER_BUILD]           # install the project after each link (qmake QMAKE_POST_LINK += "make install")
#     [INSTALL_DEPS_AFTER_BUILD]      # same, then bundle the dependencies with install/install_recurse
#                                     # (qmake QMAKE_POST_LINK += "make install install_deps").
#                                     # Disabled globally with -DREMAKEN_INSTALL_AFTER_BUILD=OFF
# )
#
# The template (library, application, bundle) is deduced from the target type.
# Sets PROJECTDEPLOYDIR and TARGETDEPLOYDIR in the calling scope (TARGETDEPLOYDIR is a generator
# expression with multi-configuration generators).

function(remaken_target target)
    cmake_parse_arguments(RK "USE_STATIC_WINRT;INSTALL_AFTER_BUILD;INSTALL_DEPS_AFTER_BUILD"
        "FRAMEWORK;VERSION;INSTALLSUBDIR;PROJECTDEPLOYDIR;TARGETDEPLOYDIR;XPCF_XML;PKGCONFIG_TEMPLATE"
        "DEPENDENCIESCONFIG;INTERFACES;REMOVE_LIBS" ${ARGN})
    if(RK_UNPARSED_ARGUMENTS)
        message(FATAL_ERROR "remaken_target(${target}) : unknown arguments ${RK_UNPARSED_ARGUMENTS}")
    endif()
    if(NOT TARGET ${target})
        message(FATAL_ERROR "remaken_target(${target}) : ${target} is not a target. Call add_library()/add_executable() first.")
    endif()

    set(_rk_srcdir "${CMAKE_CURRENT_SOURCE_DIR}")
    set(_rk_rulesdir "${_rk_srcdir}/${REMAKEN_BUILD_RULES_FOLDER}/${REMAKEN_FULL_PLATFORM}")
    set(_rk_static_winrt ${RK_USE_STATIC_WINRT})
    _remaken_target_cppstd(${target} _rk_cppstd)

    # ------------------------------------------------------------------
    # Template deduced from the target type
    # ------------------------------------------------------------------
    get_target_property(_type ${target} TYPE)
    if(_type STREQUAL "STATIC_LIBRARY")
        set(_rk_kind lib)
        set(_rk_linkmode static)
    elseif(_type STREQUAL "SHARED_LIBRARY" OR _type STREQUAL "MODULE_LIBRARY")
        set(_rk_kind lib)
        set(_rk_linkmode shared)
    elseif(_type STREQUAL "EXECUTABLE")
        set(_rk_kind app)
    else()
        message(FATAL_ERROR "remaken_target(${target}) : unsupported target type ${_type}")
    endif()

    # ------------------------------------------------------------------
    # DEPENDENCIESCONFIG
    # ------------------------------------------------------------------
    set(_depcfg ${RK_DEPENDENCIESCONFIG})
    if(NOT _depcfg)
        if(_rk_kind STREQUAL "app")
            message(STATUS "[remaken] DEPENDENCIESCONFIG is not defined : defaulting to shared dependencies mode")
            set(_depcfg shared)
        else()
            set(_depcfg ${_rk_linkmode})
        endif()
    endif()
    set(_known sharedlib shared staticlib static recursive recurse install install_recurse
               ignore_transitive externaldeps libgroup use_remaken_parser verbose)
    foreach(_flag IN LISTS _depcfg)
        if(NOT _flag IN_LIST _known)
            message(WARNING "remaken_target(${target}) : unknown DEPENDENCIESCONFIG flag '${_flag}'")
        endif()
    endforeach()
    set(_rk_deplinkmode shared)
    if("static" IN_LIST _depcfg OR "staticlib" IN_LIST _depcfg)
        set(_rk_deplinkmode static)
    endif()
    set(_rk_install_recurse FALSE)
    set(_rk_install FALSE)
    set(_rk_recurse FALSE)
    if("install_recurse" IN_LIST _depcfg)
        set(_rk_install_recurse TRUE)
        set(_rk_install TRUE)
        set(_rk_recurse TRUE)
    endif()
    if("install" IN_LIST _depcfg)
        set(_rk_install TRUE)
    endif()
    if("recurse" IN_LIST _depcfg OR "recursive" IN_LIST _depcfg)
        set(_rk_recurse TRUE)
    endif()
    set(_rk_ignore_transitive FALSE)
    if("ignore_transitive" IN_LIST _depcfg)
        set(_rk_ignore_transitive TRUE)
    endif()
    set(_rk_externaldeps FALSE)
    if("externaldeps" IN_LIST _depcfg)
        set(_rk_externaldeps TRUE)
    endif()
    # libgroup : all the dependencies libraries in one linker group (-Wl,--start-group ... -Wl,--end-group),
    # so that cyclic static dependencies resolve. Ignored on Windows and Apple platforms (no --start-group)
    set(_rk_libgroup FALSE)
    if("libgroup" IN_LIST _depcfg AND NOT WIN32 AND NOT APPLE)
        set(_rk_libgroup TRUE)
    endif()
    set(_REMAKEN_VERBOSE FALSE)
    if("verbose" IN_LIST _depcfg)
        set(_REMAKEN_VERBOSE TRUE)
    endif()
    # Warning : app targetdeploydir depends on DEPENDENCIESCONFIG, and lib depends on its type
    if(_rk_kind STREQUAL "app")
        set(_rk_linkmode ${_rk_deplinkmode})
    endif()
    set_target_properties(${target} PROPERTIES
        REMAKEN_LINKMODE ${_rk_linkmode}
        REMAKEN_DEPLINKMODE ${_rk_deplinkmode})

    # ------------------------------------------------------------------
    # FRAMEWORK, VERSION and install paths (remaken_installpath_define.pri)
    # ------------------------------------------------------------------
    set(_framework "${RK_FRAMEWORK}")
    if(NOT _framework)
        if(_rk_kind STREQUAL "lib")
            message(FATAL_ERROR "FRAMEWORK must be given to remaken_target(${target}). A typical definition is FRAMEWORK ${target}.")
        endif()
        message(STATUS "[remaken] FRAMEWORK is not defined : defaulting to ${target}")
        set(_framework "${target}")
    endif()
    set(_version "${RK_VERSION}")
    if(NOT _version)
        set(_version "${PROJECT_VERSION}")
    endif()
    if(NOT _version)
        message(FATAL_ERROR "remaken_target(${target}) : no VERSION given and project() has no VERSION")
    endif()

    if(RK_PROJECTDEPLOYDIR)
        get_filename_component(_projectdeploydir "${RK_PROJECTDEPLOYDIR}" ABSOLUTE BASE_DIR "${CMAKE_CURRENT_SOURCE_DIR}")
    elseif(RK_INSTALLSUBDIR)
        set(_projectdeploydir "${REMAKENDEPSFOLDER}/${REMAKEN_TARGET_PLATFORM}/${RK_INSTALLSUBDIR}/${_framework}/${_version}")
    else()
        set(_projectdeploydir "${REMAKENDEPSFOLDER}/${REMAKEN_TARGET_PLATFORM}/${_framework}/${_version}")
    endif()
    message(STATUS "[remaken] ${target} : PROJECTDEPLOYDIR = ${_projectdeploydir}")

    # build modes : debug and/or release
    get_property(_rk_multi GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
    if(_rk_multi)
        set(_rk_modes debug release)
    elseif(CMAKE_BUILD_TYPE STREQUAL "Debug")
        set(_rk_modes debug)
    else()
        set(_rk_modes release)
    endif()

    if(_rk_kind STREQUAL "lib")
        set(_subdir lib)
    else()
        set(_subdir bin)
    endif()
    foreach(_mode IN LISTS _rk_modes)
        if(RK_TARGETDEPLOYDIR)
            set(_rk_targetdeploydir_${_mode} "${RK_TARGETDEPLOYDIR}")
        else()
            set(_rk_targetdeploydir_${_mode} "${_projectdeploydir}/${_subdir}/${REMAKEN_TARGET_ARCH}/${_rk_linkmode}/${_mode}")
        endif()
    endforeach()
    if(_rk_multi)
        set(_targetdeploydir_expr "$<IF:$<CONFIG:Debug>,${_rk_targetdeploydir_debug},${_rk_targetdeploydir_release}>")
    else()
        set(_targetdeploydir_expr "${_rk_targetdeploydir_${_rk_modes}}")
    endif()
    message(STATUS "[remaken] ${target} : TARGETDEPLOYDIR = ${_targetdeploydir_expr}")
    set_target_properties(${target} PROPERTIES
        REMAKEN_PROJECTDEPLOYDIR "${_projectdeploydir}"
        REMAKEN_TARGETDEPLOYDIR "${_targetdeploydir_expr}")

    # ------------------------------------------------------------------
    # Platform specific target settings
    # ------------------------------------------------------------------
    _remaken_platform_settings(${target})

    # ------------------------------------------------------------------
    # Package metadata (remaken_manifest.prf)
    # ------------------------------------------------------------------
    set(_infofile "${CMAKE_CURRENT_BINARY_DIR}/${target}-${_version}_${REMAKEN_INFO_SUFFIX}")
    set(_info "platform=${REMAKEN_TARGET_PLATFORM}\n")
    if(_rk_cppstd)
        string(APPEND _info "cppstd=${_rk_cppstd}\n")
    endif()
    if(WIN32)
        if(_rk_static_winrt)
            string(APPEND _info "runtime=staticCRT\n")
        else()
            string(APPEND _info "runtime=dynamicCRT\n")
        endif()
    endif()
    _remaken_write_if_changed("${_infofile}" "${_info}")

    # ------------------------------------------------------------------
    # Dependencies (packagedependencies.pri)
    # ------------------------------------------------------------------
    message(STATUS "----------------------------------------------------------------")
    message(STATUS "STEP => PREPARE - Project dependencies analysis (${target})")
    message(STATUS "----------------------------------------------------------------")
    file(MAKE_DIRECTORY "${_rk_rulesdir}")
    _remaken_apply_configure_conditions(${target} "${_rk_rulesdir}")
    _remaken_target_defines(${target} _defines)

    if(_rk_linkmode STREQUAL "static")
        set(_pkgdepfilename packagedependencies-static.txt)
        set(_extradepfilename extra-packages-static.txt)
    else()
        set(_pkgdepfilename packagedependencies.txt)
        set(_extradepfilename extra-packages.txt)
    endif()
    set(_rk_pkgdepfile "${_rk_rulesdir}/${_pkgdepfilename}")
    set(_extradepfile "${_rk_rulesdir}/${_extradepfilename}")

    _remaken_platform_files("${_rk_srcdir}" packagedependencies _pkgfiles)
    _remaken_aggregate_deps_files(${target} ${_rk_deplinkmode} "${_defines}" _content ${_pkgfiles})
    if(_content STREQUAL "")
        file(REMOVE "${_rk_pkgdepfile}")
    else()
        _remaken_write_if_changed("${_rk_pkgdepfile}" "${_content}")
    endif()
    _remaken_platform_files("${_rk_srcdir}" extra-packages _extrafiles)
    _remaken_aggregate_deps_files(${target} ${_rk_deplinkmode} "${_defines}" _content ${_extrafiles})
    if(_content STREQUAL "")
        file(REMOVE "${_extradepfile}")
    else()
        _remaken_write_if_changed("${_extradepfile}" "${_content}")
    endif()

    # recursive dependencies
    set(_depfiles "")
    set(_rk_static_transitive "")
    if(EXISTS "${_rk_pkgdepfile}")
        set(_depfiles "${_rk_pkgdepfile}")
        if(_rk_recurse)
            _remaken_populate_sub_dependencies(${target} "${_rk_pkgdepfile}" ${_rk_deplinkmode} _depfiles _tree)
            # complete dependencies list for information
            set(_all "")
            foreach(_f IN LISTS _depfiles)
                file(STRINGS "${_f}" _lines)
                foreach(_l IN LISTS _lines)
                    if(NOT _l IN_LIST _all)
                        list(APPEND _all "${_l}")
                    endif()
                endforeach()
            endforeach()
            string(JOIN "\n" _all_str ${_all})
            _remaken_write_if_changed("${CMAKE_CURRENT_BINARY_DIR}/${target}-${_pkgdepfilename}" "${_all_str}\n")
            _remaken_verbose("---- Complete dependencies tree for project ${target} :")
            foreach(_t IN LISTS _tree)
                _remaken_verbose("    ${_t}")
            endforeach()
            _remaken_static_transitive_deps(${target} "${_tree}" _rk_static_transitive)
            if(_rk_static_transitive)
                message(STATUS "---- Static transitive dependencies in project ${target} : ${_rk_static_transitive}")
            endif()
        endif()
    endif()

    # resolve and apply flags for each build mode
    foreach(_mode IN LISTS _rk_modes)
        if("use_remaken_parser" IN_LIST _depcfg)
            _remaken_parse_remaken_buildinfo(${_mode} ${_rk_linkmode} _deps)
        else()
            _remaken_resolve_dependencies(${target} ${_mode} ${_rk_linkmode} ${_rk_deplinkmode} "${_depfiles}" _deps)
        endif()
        set(_cond "")
        if(_rk_multi)
            if(_mode STREQUAL "debug")
                set(_cond "$<CONFIG:Debug>")
            else()
                set(_cond "$<NOT:$<CONFIG:Debug>>")
            endif()
        endif()
        _remaken_apply_flags(${target} _deps "${_cond}")
    endforeach()
    message(STATUS "----------------------------------------------------------------")

    # pkg-config file of the package
    set(_pcfile "")
    if(_rk_kind STREQUAL "lib")
        if(RK_PKGCONFIG_TEMPLATE)
            set(_pctemplate "${RK_PKGCONFIG_TEMPLATE}")
        elseif(EXISTS "${_rk_srcdir}/remaken-${target}.pc.in")
            set(_pctemplate "${_rk_srcdir}/remaken-${target}.pc.in")
        elseif(EXISTS "${_rk_srcdir}/bcom-${target}.pc.in")
            set(_pctemplate "${_rk_srcdir}/bcom-${target}.pc.in")
        else()
            set(_pctemplate "${REMAKEN_RULES_CMAKE_DIR}/template-pkgconfig.pc.in")
        endif()
        _remaken_verbose("--> [INFO] using file ${_pctemplate} as pkgconfig template source")
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${_pctemplate}")
        file(READ "${_pctemplate}" _pc)
        string(REPLACE "@TARGET@" "${target}" _pc "${_pc}")
        string(REPLACE "@VERSION@" "${_version}" _pc "${_pc}")
        set(_pcfile "${CMAKE_CURRENT_BINARY_DIR}/remaken-${target}.pc")
        _remaken_write_if_changed("${_pcfile}" "${_pc}")
    endif()

    # packageignoreinstall.txt
    _remaken_aggregate_ignore_files("${_rk_srcdir}" _ignore)
    set(_ignorefile "${_rk_rulesdir}/packageignoreinstall.txt")
    _remaken_write_if_changed("${_ignorefile}" "${_ignore}")

    # ------------------------------------------------------------------
    # Installation
    # ------------------------------------------------------------------
    if(_rk_multi)
        foreach(_mode IN LISTS _rk_modes)
            if(_mode STREQUAL "debug")
                set(_configs Debug)
            else()
                set(_configs Release RelWithDebInfo MinSizeRel)
            endif()
            _remaken_install_target(${target} "${_rk_targetdeploydir_${_mode}}" CONFIGURATIONS ${_configs})
        endforeach()
    else()
        _remaken_install_target(${target} "${_rk_targetdeploydir_${_rk_modes}}")
    endif()

    set(_package_files "${_infofile}" "${_ignorefile}")
    foreach(_f "${_rk_pkgdepfile}" "${_extradepfile}" "${_pcfile}")
        if(_f AND EXISTS "${_f}")
            list(APPEND _package_files "${_f}")
        endif()
    endforeach()
    install(FILES ${_package_files} DESTINATION "${_projectdeploydir}")
    if(RK_INTERFACES)
        install(FILES ${RK_INTERFACES} DESTINATION "${_projectdeploydir}/interfaces")
    endif()

    # dependencies installation with the target (install_dependencies.pri)
    set(_rk_xpcf_xml "${RK_XPCF_XML}")
    _remaken_install_dependencies(${target})
    if(REMAKEN_INSTALL_AFTER_BUILD AND (RK_INSTALL_AFTER_BUILD OR RK_INSTALL_DEPS_AFTER_BUILD))
        _remaken_install_after_build(${target} "${RK_INSTALL_DEPS_AFTER_BUILD}")
    endif()

    set(PROJECTDEPLOYDIR "${_projectdeploydir}" PARENT_SCOPE)
    set(TARGETDEPLOYDIR "${_targetdeploydir_expr}" PARENT_SCOPE)
endfunction()

# ---------------------------------------------------------------------------
# install(TARGETS) in TARGETDEPLOYDIR
# ---------------------------------------------------------------------------
function(_remaken_install_target target dir)
    # Strip installed binaries in Release/MinSizeRel, as qmake does on 'make install'
    # (CMake only strips when CMAKE_INSTALL_DO_STRIP is set, evaluated at install time)
    if(REMAKEN_STRIP_RELEASE AND CMAKE_STRIP AND NOT MSVC)
        install(CODE "if(CMAKE_INSTALL_CONFIG_NAME MATCHES \"^(Release|MinSizeRel)$\")
    set(CMAKE_INSTALL_DO_STRIP ON)
endif()")
    endif()
    install(TARGETS ${target} ${ARGN}
        RUNTIME DESTINATION "${dir}"
        LIBRARY DESTINATION "${dir}"
        ARCHIVE DESTINATION "${dir}"
        BUNDLE DESTINATION "${dir}")
    get_target_property(_type ${target} TYPE)
    if(MSVC AND NOT _type STREQUAL "STATIC_LIBRARY")
        install(FILES "$<TARGET_PDB_FILE:${target}>" DESTINATION "${dir}" ${ARGN} OPTIONAL)
    endif()
endfunction()

# ---------------------------------------------------------------------------
# Platform specific settings (templatelibconfig.pri / templateappconfig.pri / templatelibbundle.pri)
# Relies on _rk_* variables from remaken_target()
# ---------------------------------------------------------------------------
function(_remaken_platform_settings target)
    get_target_property(_type ${target} TYPE)

    # qmake default CONFIG += warn_on : added after the project flags, as qmake does
    # (for instance -Wall re-enables -Wswitch, which takes precedence over a previous -Werror=switch-enum)
    if(REMAKEN_WARN_ON)
        if(MSVC)
            target_compile_options(${target} PRIVATE $<$<COMPILE_LANGUAGE:C,CXX>:/W3>)
        elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
            target_compile_options(${target} PRIVATE $<$<COMPILE_LANGUAGE:C,CXX>:-Wall> $<$<COMPILE_LANGUAGE:C,CXX>:-Wextra>)
        endif()
    endif()

    if(WIN32)
        # Define macro for handling __declspec(dllexport) for current build target
        if(_type STREQUAL "SHARED_LIBRARY" OR _type STREQUAL "MODULE_LIBRARY")
            target_compile_definitions(${target} PRIVATE ${target}_API_DLLEXPORT)
        endif()
        if(MSVC)
            # multiprocessor build
            if(CMAKE_GENERATOR MATCHES "Visual Studio")
                target_compile_options(${target} PRIVATE /MP8)
            endif()
            # specify to use the static version of the windows runtime.
            # this value must be used only for full static builds as since VS2017, mixing both static and
            # dynamic runtimes at link time is prohibited.
            if(_rk_static_winrt)
                set_target_properties(${target} PROPERTIES MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
            else()
                set_target_properties(${target} PROPERTIES MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>DLL")
            endif()
        endif()
        if(CMAKE_RC_COMPILER AND NOT _type STREQUAL "STATIC_LIBRARY")
            _remaken_windows_rc(${target})
        endif()
    endif()

    if(APPLE AND _type STREQUAL "SHARED_LIBRARY")
        # the install_name of the library is its deployment folder : this name ensures later calls of
        # macdylibbundler will correctly work when deploying this library with an executable
        if(_rk_multi)
            set(_installname "$<IF:$<CONFIG:Debug>,${_rk_targetdeploydir_debug},${_rk_targetdeploydir_release}>")
        else()
            set(_installname "${_rk_targetdeploydir_${_rk_modes}}")
        endif()
        set_target_properties(${target} PROPERTIES
            INSTALL_NAME_DIR "${_installname}"
            BUILD_WITH_INSTALL_NAME_DIR ON)
    endif()
    if(APPLE AND NOT CMAKE_OSX_ARCHITECTURES AND REMAKEN_TARGET_ARCH MATCHES "^(x86_64|i386|arm64)$")
        set_target_properties(${target} PROPERTIES OSX_ARCHITECTURES "${REMAKEN_TARGET_ARCH}")
    endif()

    # versioned shared library names (libfoo.so.1.2.3 + symlinks), as qmake does on unix(e)s
    if(_type STREQUAL "SHARED_LIBRARY" AND UNIX AND NOT ANDROID)
        get_target_property(_v ${target} VERSION)
        if(NOT _v)
            string(REGEX MATCH "^[0-9]+" _major "${_version}")
            set_target_properties(${target} PROPERTIES VERSION "${_version}" SOVERSION "${_major}")
        endif()
    endif()
endfunction()

# Windows resources : version information (equivalent of QMAKE_TARGET_* variables)
function(_remaken_windows_rc target)
    if(NOT REMAKEN_TARGET_COMPANY)
        set(REMAKEN_TARGET_COMPANY "b<>com")
    endif()
    set(_copyright "${PRODUCT_BRIEF_COPYRIGHT}")
    if(NOT _copyright)
        string(TIMESTAMP _year "%Y")
        set(_copyright "Copyright (c) ${_year} ${REMAKEN_TARGET_COMPANY}")
    endif()
    string(REGEX MATCHALL "[0-9]+" _vparts "${_version}")
    list(APPEND _vparts 0 0 0 0)
    list(SUBLIST _vparts 0 4 _vparts)
    string(JOIN "," _vcomma ${_vparts})
    get_target_property(_type ${target} TYPE)
    if(_type STREQUAL "EXECUTABLE")
        set(_filetype "VFT_APP")
        set(_ext "exe")
    else()
        set(_filetype "VFT_DLL")
        set(_ext "dll")
    endif()
    set(_rc "#include <windows.h>
VS_VERSION_INFO VERSIONINFO
FILEVERSION ${_vcomma}
PRODUCTVERSION ${_vcomma}
FILEFLAGSMASK 0x3fL
FILEOS VOS_NT_WINDOWS32
FILETYPE ${_filetype}
FILESUBTYPE VFT2_UNKNOWN
BEGIN
    BLOCK \"StringFileInfo\"
    BEGIN
        BLOCK \"040904b0\"
        BEGIN
            VALUE \"CompanyName\", \"${REMAKEN_TARGET_COMPANY}\\0\"
            VALUE \"FileDescription\", \"${target}\\0\"
            VALUE \"FileVersion\", \"${_version}\\0\"
            VALUE \"LegalCopyright\", \"${_copyright}\\0\"
            VALUE \"OriginalFilename\", \"${target}.${_ext}\\0\"
            VALUE \"ProductName\", \"${target}\\0\"
            VALUE \"ProductVersion\", \"${_version}\\0\"
        END
    END
    BLOCK \"VarFileInfo\"
    BEGIN
        VALUE \"Translation\", 0x0409, 1200
    END
END
")
    set(_rcfile "${CMAKE_CURRENT_BINARY_DIR}/${target}_resource.rc")
    _remaken_write_if_changed("${_rcfile}" "${_rc}")
    target_sources(${target} PRIVATE "${_rcfile}")
endfunction()
