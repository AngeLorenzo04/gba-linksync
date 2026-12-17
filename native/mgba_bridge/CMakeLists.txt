cmake_minimum_required(VERSION 3.16)
set(CMAKE_POLICY_VERSION_MINIMUM 3.5 CACHE STRING "" FORCE)
project(mgba_bridge C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# Isolate mGBA's target name so it never collides with parent Flutter's BINARY_NAME
set(BINARY_NAME "mgba")

# Build only the static GBA core of mGBA (no Qt, no SDL, no external heavy deps)
set(LIBMGBA_ONLY ON CACHE BOOL "" FORCE)
set(M_CORE_GBA ON CACHE BOOL "" FORCE)
set(M_CORE_GB OFF CACHE BOOL "" FORCE)
set(USE_SQLITE3 OFF CACHE BOOL "" FORCE)
set(USE_ZLIB OFF CACHE BOOL "" FORCE)
set(USE_PNG OFF CACHE BOOL "" FORCE)
set(USE_LIBZIP OFF CACHE BOOL "" FORCE)
set(USE_LZMA OFF CACHE BOOL "" FORCE)
set(USE_FFMPEG OFF CACHE BOOL "" FORCE)
set(USE_DEBUGGERS OFF CACHE BOOL "" FORCE)
set(USE_GDB_STUB OFF CACHE BOOL "" FORCE)
set(USE_EDITLINE OFF CACHE BOOL "" FORCE)
set(USE_LUA OFF CACHE BOOL "" FORCE)
set(ENABLE_SCRIPTING OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED OFF CACHE BOOL "" FORCE)
set(BUILD_STATIC ON CACHE BOOL "" FORCE)

add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/../mgba ${CMAKE_CURRENT_BINARY_DIR}/mgba_build EXCLUDE_FROM_ALL)

add_library(mgba_bridge SHARED
    mgba_bridge.c
    miniaudio_impl.c
)

if(NOT MSVC)
    set_source_files_properties(miniaudio_impl.c PROPERTIES COMPILE_FLAGS "-w")
else()
    set_source_files_properties(miniaudio_impl.c PROPERTIES COMPILE_FLAGS "/w")
endif()

target_include_directories(mgba_bridge
    PUBLIC
        ${CMAKE_CURRENT_SOURCE_DIR}
    PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/../mgba/include
        ${CMAKE_CURRENT_BINARY_DIR}/mgba_build/include
)

target_link_libraries(mgba_bridge PRIVATE mgba)
if(UNIX)
    target_link_libraries(mgba_bridge PRIVATE m ${CMAKE_DL_LIBS})
    if(ANDROID)
        target_link_libraries(mgba_bridge PRIVATE android log)
    else()
        find_package(Threads REQUIRED)
        target_link_libraries(mgba_bridge PRIVATE Threads::Threads)
    endif()
elseif(WIN32)
    target_link_libraries(mgba_bridge PRIVATE winmm)
endif()

# Always optimize emulation core even when Flutter runs in Debug mode
if(NOT MSVC)
    target_compile_options(mgba PRIVATE -O3 -DNDEBUG -fomit-frame-pointer)
    target_compile_options(mgba_bridge PRIVATE -O3 -DNDEBUG -fomit-frame-pointer)
else()
    target_compile_options(mgba PRIVATE /O2 /DNDEBUG)
    target_compile_options(mgba_bridge PRIVATE /O2 /DNDEBUG)
endif()

option(BUILD_SMOKE_TEST "Build standalone C smoke test" ON)
if(BUILD_SMOKE_TEST AND NOT ANDROID)
    add_executable(mgba_bridge_smoke_test smoke_test.c)
    target_link_libraries(mgba_bridge_smoke_test PRIVATE mgba_bridge)
endif()
