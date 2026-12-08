cmake_minimum_required(VERSION 3.10)

# The library file must be called libriru_<name>.so: rirud (Riru's daemon) only picks up
# riru/lib{,64}/libriru_*.so from Magisk module directories.
project(riru_vector)

# Vector's native engine uses C++20 modules (*.ixx), so the standard stays at 23 like upstream.
set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# String macros arrive as plain CMake variables (see riru/build.gradle.kts) and are turned into
# definitions here, because CMake escapes the quotes correctly for every generator and OS.
foreach (v VECTOR_VERSION_NAME VECTOR_INJECTED_PACKAGE_NAME VECTOR_MANAGER_PACKAGE_NAME)
    if (NOT DEFINED ${v})
        message(FATAL_ERROR "${v} is not set (riru/build.gradle.kts passes it)")
    endif ()
endforeach ()
add_compile_definitions(
        VERSION_NAME="${VECTOR_VERSION_NAME}"
        INJECTED_PACKAGE_NAME="${VECTOR_INJECTED_PACKAGE_NAME}"
        MANAGER_PACKAGE_NAME="${VECTOR_MANAGER_PACKAGE_NAME}")

add_subdirectory(${VECTOR_ROOT}/native native)


# Thin LTO for this one shared library only (not daemon/dex2oat, which build the same `native`
# sources in their own, separate CMake trees and are left untouched). Scope: this .so is mapped
# into every forked app process by Riru, so a smaller, better-inlined binary helps every fork,
# not just this module's own runtime. Experimental: if a toolchain ever rejects the flag, the
# build must fail loudly here rather than silently lose the optimization.
include(CheckCXXCompilerFlag)
check_cxx_compiler_flag("-flto=thin" VECTOR_RIRU_LTO_SUPPORTED)
if (VECTOR_RIRU_LTO_SUPPORTED AND CMAKE_BUILD_TYPE MATCHES "Rel")
    message(STATUS "riru: enabling thin LTO (release build only)")
    add_compile_options(-flto=thin)
    add_link_options(-flto=thin)
else ()
    message(STATUS "riru: thin LTO not enabled (debug build or unsupported by this toolchain)")
endif ()

add_library(${PROJECT_NAME} SHARED riru_module.cpp ipc_bridge.cpp)
# include/ holds ipc_bridge.h and riru.h (copied from RikkaApps/Riru by the build script)
target_include_directories(${PROJECT_NAME} PUBLIC include)

target_link_libraries(${PROJECT_NAME} native log)

if (DEFINED DEBUG_SYMBOLS_PATH)
    message(STATUS "Debug symbols will be placed at ${DEBUG_SYMBOLS_PATH}")
    add_custom_command(TARGET ${PROJECT_NAME} POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E make_directory ${DEBUG_SYMBOLS_PATH}/${ANDROID_ABI}
            COMMAND ${CMAKE_OBJCOPY} --only-keep-debug $<TARGET_FILE:${PROJECT_NAME}>
            ${DEBUG_SYMBOLS_PATH}/${ANDROID_ABI}/${PROJECT_NAME}.debug
            COMMAND ${CMAKE_STRIP} --strip-all $<TARGET_FILE:${PROJECT_NAME}>
            COMMAND ${CMAKE_OBJCOPY} --add-gnu-debuglink ${DEBUG_SYMBOLS_PATH}/${ANDROID_ABI}/${PROJECT_NAME}.debug
            $<TARGET_FILE:${PROJECT_NAME}>)
endif()
