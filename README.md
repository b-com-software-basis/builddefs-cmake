# Builddefs-cmake documentation
```builddefs-cmake``` is the [CMake](https://cmake.org) port of the ```builddefs-qmake``` rules. It provides homogeneous ```c++``` builds for ```shared libraries```, ```static libraries```, ```bundles``` and ```executables```, installed in the [remaken](https://github.com/b-com-software-basis/remaken) package format.

It provides the same binaries dependencies management : dependencies are declared in ```packagedependencies.txt``` files and can come from remaken repositories (github, b-com/gitlab, artifactory, nexus, http, path), [vcpkg](https://github.com/microsoft/vcpkg), [conan](https://conan.io/) or system package managers (apt, yum, [brew](https://brew.sh/), [chocolatey](https://chocolatey.org/) ...), as long as the dependency provides a [pkg-config](https://www.freedesktop.org/wiki/Software/pkg-config/) file describing its include and link options.

The rules use the ```pkg-config``` files to feed the include and link flags of the target, avoiding the need for the developer to maintain the flags in the project file.

Requirements : CMake >= 3.16, pkg-config, and conan / remaken when the corresponding features are used.

## Quick start

### Library

```cmake
cmake_minimum_required(VERSION 3.16)
project(mylib VERSION 1.0.0 LANGUAGES CXX)

include(findremakenrules.cmake)   # copy of builddefs-cmake/findremakenrules.cmake
include(RemakenRules)

set(CMAKE_CXX_STANDARD 17)

add_library(mylib SHARED src/mylib.cpp)          # STATIC, SHARED or MODULE (bundle/plugin)
target_include_directories(mylib PUBLIC interfaces)
target_compile_definitions(mylib PRIVATE WITH_FEATURE_X)   # conditions of packagedependencies.txt

remaken_target(mylib
    FRAMEWORK mylib
    DEPENDENCIESCONFIG shared recurse
    INTERFACES interfaces/mylib.h)
```

### Application

```cmake
cmake_minimum_required(VERSION 3.16)
project(myapp VERSION 1.0.0 LANGUAGES CXX)

include(findremakenrules.cmake)
include(RemakenRules)

set(CMAKE_CXX_STANDARD 17)

add_executable(myapp src/main.cpp)
remaken_target(myapp DEPENDENCIESCONFIG shared install_recurse)
```

### Build, install

```bash
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build
cmake --install build                     # installs the package in PROJECTDEPLOYDIR
cmake --build build --target install_deps # install + bundle shared dependencies (install/install_recurse)
```

Multi-configuration generators (Visual Studio, Xcode, Ninja Multi-Config) are supported : dependencies are resolved for both ```debug``` and ```release``` modes and the right flags are selected for each configuration. This replaces the ```PROJECTCONFIG = QTVS``` mode of builddefs-qmake.

## Locating the rules

```findremakenrules.cmake``` (to copy in the project, equivalent of ```findremakenrules.pri```) searches the rules in :

1. ```builddefs/cmake``` in the project folder
2. ```$REMAKEN_RULES_ROOT/cmake```
3. ```$HOME/.remaken/rules/cmake``` (```%USERPROFILE%``` on windows)
4. ```$HOME/.remaken/rules/builddefs-cmake```

and appends the folder to ```CMAKE_MODULE_PATH```. ```RemakenRules``` must be included after ```project()```.

## remaken_target()

```cmake
remaken_target(<target>
    [FRAMEWORK <name>]              # package name : mandatory for libraries, defaults to <target> for applications
    [VERSION <version>]             # defaults to PROJECT_VERSION
    [INSTALLSUBDIR <dir>]           # optional - not recommended
    [PROJECTDEPLOYDIR <dir>]        # package installation folder
    [TARGETDEPLOYDIR <dir>]         # binary installation folder
    [DEPENDENCIESCONFIG <flags>...] # see below
    [USE_STATIC_WINRT]              # windows : use the static C runtime (/MT, /MTd)
    [INTERFACES <files>...]         # headers installed in ${PROJECTDEPLOYDIR}/interfaces
    [XPCF_XML <file>]               # xpcf configuration file for the install_xpcf_deps target
    [PKGCONFIG_TEMPLATE <file>]     # .pc template
    [REMOVE_LIBS <libs>...]         # libraries removed from the dependencies link flags (qmake LIBS -= -lfoo)
    [INSTALL_AFTER_BUILD]           # install after each link (qmake QMAKE_POST_LINK += "make install")
    [INSTALL_DEPS_AFTER_BUILD])     # same + dependencies (qmake QMAKE_POST_LINK += "make install install_deps")
```

```INSTALL_AFTER_BUILD``` runs ```cmake --install``` after each link of the target. ```INSTALL_DEPS_AFTER_BUILD``` also runs ```remaken bundle``` when ```DEPENDENCIESCONFIG``` contains ```install``` or ```install_recurse```. They are enabled by default on unix only, and can be disabled for all targets with ```-DREMAKEN_INSTALL_AFTER_BUILD=OFF```. To install even when nothing was rebuilt, use ```cmake --build build --target install```.

Like qmake (packagedependencies ```LIBS``` added before the project ```LIBS```), the dependency libraries are linked before the libraries added by the project with ```target_link_libraries()```, whatever the order of the calls : static dependencies then find the system libraries they need after them (e.g. ```-lnvrtc``` for the TensorRT static libraries), even with ```--as-needed``` (default of the Ubuntu toolchain).

```REMOVE_LIBS``` removes libraries coming from the dependencies (for instance to link them again between ```-Wl,--whole-archive``` / ```-Wl,--no-whole-archive```). Like qmake ```QMAKE_LFLAGS```, such a group is given as a link option, placed before the objects and the libraries (```SHELL:``` keeps the group as is) :

```cmake
target_link_options(mylib PRIVATE "SHELL:-Wl,--whole-archive -lcolmap_sfm -Wl,--no-whole-archive")
remaken_target(mylib FRAMEWORK mylib DEPENDENCIESCONFIG shared REMOVE_LIBS colmap_sfm)
```

The template is deduced from the target type :

| qmake | CMake |
|---|---|
| ```templatelibconfig.pri``` + ```CONFIG += staticlib``` | ```add_library(<t> STATIC ...)``` |
| ```templatelibconfig.pri``` + ```CONFIG += shared``` | ```add_library(<t> SHARED ...)``` |
| ```templatelibbundle.pri``` | ```add_library(<t> MODULE ...)``` |
| ```templateappconfig.pri``` | ```add_executable(<t> ...)``` |

```remaken_target()``` sets ```PROJECTDEPLOYDIR``` and ```TARGETDEPLOYDIR``` in the calling scope (```TARGETDEPLOYDIR``` is a generator expression with multi-configuration generators), and the ```REMAKEN_PROJECTDEPLOYDIR```, ```REMAKEN_TARGETDEPLOYDIR```, ```REMAKEN_LINKMODE```, ```REMAKEN_DEPLINKMODE``` target properties.

### DEPENDENCIESCONFIG

- [```sharedlib``` | ```shared```] search and use dependencies as shared libraries
- [```staticlib``` | ```static```] search and use dependencies as static libraries
- [```recursive``` | ```recurse```] search dependencies recursively from other remaken packagedependencies information files
- [```install```] install first level shared dependencies with the target (```install_deps``` target)
- [```install_recurse```] search dependencies recursively (see [```recursive```]) and install all shared dependencies with the target
- [```ignore_transitive```] (with ```recurse```) do not link static dependencies already embedded in a shared dependency
- [```externaldeps```] dependencies include paths are added as system include paths (```-isystem``` / ```/external:I```)
- [```libgroup```] all the dependencies libraries are linked in one linker group (see [Library link order](#library-link-order))
- [```use_remaken_parser```] [EXPERIMENTAL] use ```.build-rules/<platform>/<linkmode>/<mode>/dependenciesBuildInfo.pri``` generated with ```remaken configure``` instead of parsing the dependencies
- [```verbose```] verbose output (or ```-DREMAKEN_VERBOSE=ON``` for all targets)

When ```DEPENDENCIESCONFIG``` is not given, libraries use their own link mode and applications use shared dependencies.

### Library link order

With static libraries, GNU ld (and lld) resolve symbols in a single pass, from left to right: a library must appear *after* the ones that need it. When static libraries depend on each other in a cycle (for example the static MKL libraries shipped with Open3D: ```mkl_tbb_thread``` needs symbols from ```mkl_core```, which is listed first), the link fails with ```undefined reference``` errors, whatever the order of the dependencies.

The ```libgroup``` flag of ```DEPENDENCIESCONFIG``` (```libgroup``` of builddefs-qmake) fixes this by wrapping all the dependencies libraries in a linker group:

    -Wl,--start-group <all the dependencies libs> -Wl,--end-group

The linker then rescans the libraries of the group until no new symbol gets resolved, so their relative order doesn't matter anymore.

    remaken_target(mylib FRAMEWORK mylib DEPENDENCIESCONFIG shared install_recurse libgroup)

- Disabled by default: without ```libgroup```, the link line is built exactly as before.
- It applies to every kind of dependency (remaken, system, vcpkg and conan packages) and generates one single group (one per configuration with multi-configuration generators), so cycles between a remaken and a conan package are handled too. The libraries added by the project with ```target_link_libraries()``` stay after the group.
- It is ignored on Windows and on Apple platforms (macOS, iOS), whose linkers don't support ```--start-group```, and for static library targets (not linked).
- ```tools/pro2cmake.py``` converts ```libgroup``` found in ```DEPENDENCIESCONFIG```, ```CONFIG``` or ```REMAKENCONFIG``` of the ```.pro``` file.

### Dependencies conditions

Conditions declared in ```packagedependencies.txt``` (```library%CONDITION```) are checked against the compile definitions of the target and of its directory : call ```target_compile_definitions()``` / ```add_compile_definitions()``` **before** ```remaken_target()```.
The ```configure_conditions.pri``` file generated by ```remaken configure``` in ```.build-rules/<platform>``` is also read.

The ```builddefs_info``` target prints the options description and the conditions found :

```bash
cmake --build build --target builddefs_info
```

## Environment and CMake variables

| Variable | Description |
|---|---|
| ```REMAKEN_PKG_ROOT``` (env) | remaken packages root folder |
| ```REMAKENDEPSFOLDER``` (cache) | remaken packages root folder. Defaults to ```$REMAKEN_PKG_ROOT```, then to the content of ```~/.remaken/.packagespath```, then to ```~/.remaken/packages``` |
| ```USERHOMEFOLDER``` | ```$HOME``` on unix(e)s, ```$USERPROFILE``` or ```$HOMEDRIVE$HOMEPATH``` on windows |
| ```REMAKEN_TARGET_ARCH``` (cache) | target architecture : x86_64, i386, arm64, android abi ... (detected) |
| ```REMAKEN_OS``` | win, linux, mac, android, ios, unix |
| ```REMAKEN_BUILD_TOOLCHAIN``` | gcc, clang, cl-14.3 ... |
| ```REMAKEN_TARGET_PLATFORM``` | ```${REMAKEN_OS}-${REMAKEN_BUILD_TOOLCHAIN}```, for instance ```linux-gcc``` |
| ```REMAKEN_FULL_PLATFORM``` | ```${REMAKEN_TARGET_PLATFORM}-${REMAKEN_TARGET_ARCH}``` |
| ```REMAKEN_VCPKG_TRIPLET``` | vcpkg triplet (detected) |
| ```REMAKEN_CONAN_EXTRA_ARGS``` (cache) | extra arguments for ```conan install``` (for instance ```-nr``` to work offline) |
| ```REMAKEN_VERBOSE``` (option) | verbose output |
| ```REMAKEN_RELEASE_O2``` (option, ON) | Release builds with GCC/Clang use ```-O2``` (as qmake) instead of CMake default ```-O3``` |
| ```REMAKEN_WARN_ON``` (option, ON) | qmake default ```CONFIG += warn_on``` : ```-Wall -Wextra``` (```/W3``` with MSVC) added after the project flags |
| ```REMAKEN_INSTALL_AFTER_BUILD``` (option, ON on unix) | honor ```INSTALL_AFTER_BUILD``` / ```INSTALL_DEPS_AFTER_BUILD``` given to ```remaken_target()``` |
| ```REMAKEN_STRIP_RELEASE``` (option, ON) | installed executables and shared libraries are stripped in Release/MinSizeRel (as qmake ```make install```), not with MSVC |
| ```REMAKEN_TARGET_COMPANY``` / ```PRODUCT_BRIEF_COPYRIGHT``` | windows version resource information (defaults to ```b<>com```) |

```PROJECTDEPLOYDIR``` defaults to ```${REMAKENDEPSFOLDER}/${REMAKEN_TARGET_PLATFORM}/[${INSTALLSUBDIR}/]${FRAMEWORK}/${VERSION}```.

```TARGETDEPLOYDIR``` defaults to ```${PROJECTDEPLOYDIR}/lib/${REMAKEN_TARGET_ARCH}/<static|shared>/<debug|release>``` for libraries, and ```${PROJECTDEPLOYDIR}/bin/...``` for applications.

## Package content

```cmake --install``` installs in ```PROJECTDEPLOYDIR``` :

	package_name/package_version/
	    [TARGET]-[VERSION]_remakeninfo.txt         package metadata (platform, cppstd, runtime)
	    remaken-[TARGET].pc                         libraries only
	    packagedependencies[-static].txt            filtered dependencies
	    extra-packages[-static].txt
	    packageignoreinstall.txt
	    interfaces/                                 INTERFACES files
	    lib|bin/[arch]/[static|shared]/[debug|release]/

The ```.pc``` file is built from ```remaken-[TARGET].pc.in``` (or ```bcom-[TARGET].pc.in```) in the project folder, or from the rules ```template-pkgconfig.pc.in```. ```@TARGET@``` and ```@VERSION@``` are replaced.

## Dependencies declaration files

The format of ```packagedependencies.txt```, ```extra-packages.txt``` and ```packageignoreinstall.txt``` files is the same as for builddefs-qmake (see the builddefs-qmake ```README.md```), including the platform specific variants (```-win```, ```-unix```, ```-mac```, ```-linux```, ```-android```).

The filtered files are generated in ```.build-rules/[REMAKEN_FULL_PLATFORM]``` in the project folder. Conan files (```conanfile.txt```, generated ```.pc``` files) are generated in ```.build-rules/[REMAKEN_FULL_PLATFORM]/[linkmode]/[debug|release]```; ```conan install``` is only run again when the requirements or settings change.

## CUDA

CMake supports CUDA natively. Enable the language and call ```remaken_cuda()``` after ```remaken_target()``` :

```cmake
project(mycuda VERSION 1.0.0 LANGUAGES CXX CUDA)
add_library(mycuda SHARED src/kernel.cu src/mycuda.cpp)
remaken_target(mycuda FRAMEWORK mycuda DEPENDENCIESCONFIG shared)
remaken_cuda(mycuda ARCHITECTURES 75 86)
```

The CUDA runtime is linked statically unless dependencies are shared (as in ```remaken_cuda_config.prf```).

When the CUDA language is enabled, the dependencies compile flags other than ```-D```/```-I```/```-isystem``` are given to nvcc through ```-Xcompiler```. Use ```$<$<COMPILE_LANGUAGE:CXX>:...>``` for your own host-only flags.

## Converting qmake projects

```tools/pro2cmake.py``` generates a ```CMakeLists.txt``` next to each ```.pro``` file found in a folder (and copies ```findremakenrules.cmake``` next to the ```findremakenrules.pri``` files used) :

```bash
python3 tools/pro2cmake.py <folder>           # dry run : lists the projects and the conversion warnings
python3 tools/pro2cmake.py <folder> --write   # writes the CMakeLists.txt files
```

The ```.pro``` and the project ```.pri``` files are evaluated for each platform (linux, android, mac, windows) and each configuration (debug, release) : the differences become CMake conditions and generator expressions. ```SOURCES```, ```HEADERS```, ```INCLUDEPATH```, ```DEFINES```, ```QMAKE_CXXFLAGS```, ```LIBS```, ```QMAKE_LFLAGS```, ```INSTALLS``` (including ```cp``` extra commands), ```LIBS -=``` and nvcc ```CUDA_SOURCES``` are converted.

## Differences with builddefs-qmake

- ```PROJECTCONFIG = QTVS``` and ```remaken_install_target.pri``` are not needed : CMake natively generates Visual Studio solutions with debug and release configurations.
- ```install_deps``` / ```install_xpcf_deps``` are build targets (```cmake --build build --target install_deps```) that run ```cmake --install``` then ```remaken bundle``` / ```remaken bundleXpcf```.
- ```b-com``` and ```path``` repository types and system tool identifiers (```apt```, ```brew``` ...) without ```@system``` are handled as documented in the builddefs-qmake README.
- vcpkg dependencies flags are actually queried with pkg-config.
- A dependency reached through several packages is only processed once.
- Visual Studio 2022 17.0 (```_MSC_VER``` 1930) is mapped to ```cl-14.3```.

Not ported : JUCE and Unity rules, mac audio bundles / Rez / resmerger rules, windows NSIS setups, code analysis rules (vera++, rats, coverage), Objective-C rules (CMake supports the ```OBJCXX``` language natively), qmake specific ```use_brew_llvm``` (set ```CMAKE_CXX_COMPILER``` instead).
