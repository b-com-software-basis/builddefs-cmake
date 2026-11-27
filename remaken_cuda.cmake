# builddefs-cmake : CUDA support (equivalent of cuda/remaken_cuda_config.prf)
#
# CMake natively supports CUDA : enable the language in project() :
#   project(myproject VERSION 1.0.0 LANGUAGES CXX CUDA)
# then add the .cu files to the target sources and call :
#   remaken_cuda(<target> [ARCHITECTURES 75 86 ...])
#
# The CUDA runtime is linked statically, unless the dependencies are shared
# (DEPENDENCIESCONFIG shared given to remaken_target()). Call remaken_cuda() after remaken_target().

function(remaken_cuda target)
    cmake_parse_arguments(RK "" "" "ARCHITECTURES" ${ARGN})
    if(NOT CMAKE_CUDA_COMPILER)
        message(FATAL_ERROR "remaken_cuda(${target}) : CUDA language is not enabled. Use project(... LANGUAGES CXX CUDA) or enable_language(CUDA).")
    endif()
    find_package(CUDAToolkit REQUIRED)

    if(RK_ARCHITECTURES)
        set_target_properties(${target} PROPERTIES CUDA_ARCHITECTURES "${RK_ARCHITECTURES}")
    elseif(NOT CMAKE_CUDA_ARCHITECTURES)
        message(WARNING "remaken_cuda(${target}) : no ARCHITECTURES given, set default value to 35 (sm_35)")
        set_target_properties(${target} PROPERTIES CUDA_ARCHITECTURES 35)
    endif()

    get_target_property(_deplinkmode ${target} REMAKEN_DEPLINKMODE)
    if(_deplinkmode STREQUAL "shared")
        set_target_properties(${target} PROPERTIES CUDA_RUNTIME_LIBRARY Shared)
        target_link_libraries(${target} PRIVATE CUDA::cudart)
    else()
        set_target_properties(${target} PROPERTIES CUDA_RUNTIME_LIBRARY Static)
        target_link_libraries(${target} PRIVATE CUDA::cudart_static)
    endif()

    # device debug information in debug mode
    target_compile_options(${target} PRIVATE "$<$<AND:$<COMPILE_LANGUAGE:CUDA>,$<CONFIG:Debug>>:-G>")
endfunction()
