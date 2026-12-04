cmake_minimum_required(VERSION 3.22.1)

# The JNI shim for the self-owned kernel bridge. Links the Go shared library
# (libthrone.so, built from ThroneCore.aar into deployment/android-cshared) so the
# throne_* C ABI and the JNI thunks live in the same process — the bettbox shape.
#
# Gradle passes -DLIB_GOJNI_DIR=<build>/generated/throneJniLibs (the copyNativeLibs
# output). A bare `cmake` invocation without it falls back to the historical
# ../jniLibs source-tree path, which is also where this one held the libraries.

project("core")

# libcore.so is C++ (operator new/delete) and must not borrow _ZdlPv/_Znwm from
# libthrone.so: a kernel built without C++ deps (the lite edition drops OpenVPN/
# OpenConnect/naive) exports no libc++ symbols, and dlopen of libcore then fails
# with "cannot locate symbol _ZdlPv". Link the C++ runtime statically into the
# shim so it is self-contained for every flavor.
add_link_options(-static-libstdc++)

if (NOT "${CMAKE_BUILD_TYPE}" STREQUAL "Debug")
    add_compile_options(-O3)
    add_compile_options(-flto)
    add_compile_options(-g0)
    add_compile_options(-ffunction-sections -fdata-sections)
    add_compile_options(-fno-exceptions -fno-rtti)

    add_link_options(
            -flto
            -Wl,--gc-sections
            -Wl,--strip-all
            -Wl,--exclude-libs=ALL
    )

    if (${ANDROID_ABI} STREQUAL "arm64-v8a" OR ${ANDROID_ABI} STREQUAL "x86_64")
        add_link_options(-Wl,-z,max-page-size=16384)
    endif ()

    add_compile_options(-fvisibility=hidden -fvisibility-inlines-hidden)
endif ()

if (DEFINED LIB_GOJNI_DIR AND NOT "${LIB_GOJNI_DIR}" STREQUAL "")
    set(LIB_GOJNI_PATH "${LIB_GOJNI_DIR}/${ANDROID_ABI}/libthrone.so")
else ()
    set(LIB_GOJNI_PATH "${CMAKE_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}/libthrone.so")
endif ()
get_filename_component(LIB_GOJNI_ABI_DIR "${LIB_GOJNI_PATH}" DIRECTORY)

# The dual-path guard: the unpatched ThroneCore.aar has no throne_* ABI yet. The
# symbol name lives in the .so's string table, so a string probe distinguishes
# the patched library from the old one without linking anything.
set(HAS_THRONE_ABI OFF)
if (EXISTS ${LIB_GOJNI_PATH})
    file(STRINGS ${LIB_GOJNI_PATH} HAS_THRONE_ABI REGEX "throne_register_callbacks")
endif ()

if (HAS_THRONE_ABI)
    message(STATUS "libthrone.so carries the throne_* ABI for ${ANDROID_ABI}")
    add_compile_definitions(LIBCORE)
    include_directories(${LIB_GOJNI_ABI_DIR})
    link_directories(${LIB_GOJNI_ABI_DIR})
    add_library(${CMAKE_PROJECT_NAME} SHARED
            jni_helper.cpp
            core.cpp)
    target_link_libraries(${CMAKE_PROJECT_NAME}
            throne
            log)
else ()
    message(WARNING "libthrone.so has no throne_* ABI for ${ANDROID_ABI}; building the shim without the kernel bridge")
    add_library(${CMAKE_PROJECT_NAME} SHARED
            jni_helper.cpp
            core.cpp)
endif ()
