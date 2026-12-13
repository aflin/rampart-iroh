# Native Windows build of rampart-iroh (llvm-mingw: clang with the UCRT, and
# Rust's x86_64-pc-windows-gnullvm toolchain, which uses the same linker and
# C runtime).  Other platforms use the Makefile.
#
# From a shell with llvm-mingw, CMake, Ninja and cargo on PATH, and a rampart
# built for Windows:
#
#   cmake -S . -B build-win -G Ninja -DRP_PATH=C:/src/rampart/build-win
#   cmake --build build-win
#   cmake --install build-win        # into RP_PATH's modules directory
#
# As on Linux, the Rust staticlib is linked into rampart-iroh.so, so the
# module is one file.  Differences from the Makefile build:
#   * a DLL cannot leave rampart's API unresolved for the loader: it links
#     rampart.exe's import library (librampart.dll.a);
#   * the libevent headers are rampart's own Windows ones (its event-config.h
#     makes evutil_socket_t a SOCKET-sized intptr_t), not include/event2;
#   * POSIX calls go through rampart's compat layer, force-included;
#   * completions are signaled on a socket, not a pipe (libevent on Windows
#     waits only on sockets): see iroh_async_set_notify_socket().
#
# RP_PATH is rampart's process.installPath: an install prefix, or the
# build-win directory of a rampart build tree.

cmake_minimum_required(VERSION 3.20)
project(rampart-iroh C)

if(NOT WIN32)
  message(FATAL_ERROR "CMakeLists.txt is for the native Windows build; use the Makefile here")
endif()

# ---- rampart's headers, compat layer, libevent headers, import library ------
if(NOT RP_PATH)
  find_program(RAMPART_EXECUTABLE rampart)
  if(NOT RAMPART_EXECUTABLE)
    message(FATAL_ERROR "rampart not found in PATH (or pass -DRP_PATH=<rampart install prefix or build-win directory>)")
  endif()
  execute_process(
    COMMAND ${RAMPART_EXECUTABLE} -c "console.log(process.installPath)"
    RESULT_VARIABLE _res OUTPUT_VARIABLE RP_PATH ERROR_VARIABLE _err
    OUTPUT_STRIP_TRAILING_WHITESPACE)
  if(NOT _res EQUAL 0)
    message(FATAL_ERROR "rampart get installPath failed: ${_err}")
  endif()
endif()
file(TO_CMAKE_PATH "${RP_PATH}" RP_PATH)

function(iroh_find OUTVAR WHAT)
  set(found "")
  foreach(cand ${ARGN})
    if(EXISTS "${cand}")
      get_filename_component(found "${cand}" ABSOLUTE)
      break()
    endif()
  endforeach()
  if(NOT found)
    list(JOIN ARGN "\n  " _c)
    message(FATAL_ERROR "rampart-iroh: ${WHAT} not found; looked for:\n  ${_c}")
  endif()
  set(${OUTVAR} "${found}" PARENT_SCOPE)
endfunction()

iroh_find(_rp_h "rampart.h"
  "${RP_PATH}/include/rampart.h"
  "${RP_PATH}/../src/include/rampart.h")
get_filename_component(RP_INCLUDE_DIR "${_rp_h}" DIRECTORY)

iroh_find(_rp_compat_h "rampart's compat layer (rp_compat.h)"
  "${RP_PATH}/include/compat/rp_compat.h"
  "${RP_PATH}/../src/compat/win/include/rp_compat.h")
get_filename_component(RP_COMPAT_INC "${_rp_compat_h}" DIRECTORY)

# libevent: the generated event-config.h (build tree) and the public headers
iroh_find(_ev_cfg "libevent's Windows event2/event-config.h"
  "${RP_PATH}/include/event2/event-config.h"
  "${RP_PATH}/extern/libevent/include/event2/event-config.h")
get_filename_component(_ev_cfg_dir "${_ev_cfg}" DIRECTORY)
get_filename_component(EV_CFG_INC "${_ev_cfg_dir}" DIRECTORY)
iroh_find(_ev_h "libevent's event2/event.h"
  "${RP_PATH}/include/event2/event.h"
  "${RP_PATH}/../extern/libevent/include/event2/event.h")
get_filename_component(_ev_dir "${_ev_h}" DIRECTORY)
get_filename_component(EV_INC "${_ev_dir}" DIRECTORY)

iroh_find(RP_IMPLIB "rampart's import library (librampart.dll.a)"
  "${RP_PATH}/librampart.dll.a"
  "${RP_PATH}/lib/librampart.dll.a"
  "${RP_PATH}/bin/librampart.dll.a")

message(STATUS "rampart-iroh (Windows): headers ${RP_INCLUDE_DIR}, libevent ${EV_INC}, "
               "import library ${RP_IMPLIB}")

# ---- the Rust library ---------------------------------------------------------
find_program(CARGO cargo HINTS "$ENV{CARGO_HOME}/bin" "$ENV{USERPROFILE}/.cargo/bin" REQUIRED)

set(IROH_CARGO_DIR "${CMAKE_BINARY_DIR}/cargo")
set(IROH_STATICLIB "${IROH_CARGO_DIR}/release/libiroh_libevent.a")
set(IROH_LINK_RSP  "${CMAKE_BINARY_DIR}/iroh-link.rsp")

# always run: cargo decides what is out of date
add_custom_target(iroh_cargo
  COMMAND ${CMAKE_COMMAND}
          -DCARGO=${CARGO} -DSRC=${CMAKE_SOURCE_DIR}
          -DTARGET_DIR=${IROH_CARGO_DIR} -DRSP=${IROH_LINK_RSP}
          -P ${CMAKE_SOURCE_DIR}/cmake/windows/cargo_build.cmake
  BYPRODUCTS ${IROH_STATICLIB} ${IROH_LINK_RSP}
  USES_TERMINAL
  VERBATIM)

# ---- the module ---------------------------------------------------------------
add_library(rampart-iroh MODULE module/rampart-iroh.c)
add_dependencies(rampart-iroh iroh_cargo)
set_target_properties(rampart-iroh PROPERTIES PREFIX "" SUFFIX ".so"
  LINK_DEPENDS "${IROH_STATICLIB};${IROH_LINK_RSP}")
target_compile_definitions(rampart-iroh PRIVATE _WIN32_WINNT=0x0A00)
target_compile_options(rampart-iroh PRIVATE -std=c99 -Wall -O2
  "SHELL:-include \"${RP_COMPAT_INC}/rp_compat.h\"")
# rampart's libevent before include/ (whose event2/ is a POSIX copy)
target_include_directories(rampart-iroh BEFORE PRIVATE
  ${RP_INCLUDE_DIR} ${RP_COMPAT_INC} ${EV_CFG_INC} ${EV_INC})
target_include_directories(rampart-iroh PRIVATE ${CMAKE_SOURCE_DIR}/include)
target_link_options(rampart-iroh PRIVATE
  # the entry point rampart looks up; nothing else need be exported
  "${CMAKE_SOURCE_DIR}/cmake/windows/module.def"
  "-Wl,--gc-sections"
  # the toolchain runtime (libunwind) is linked in, not shipped as a DLL;
  # pthread functions come from rampart.exe through RP_IMPLIB
  -static)
target_link_libraries(rampart-iroh PRIVATE
  ${IROH_STATICLIB} ${RP_IMPLIB} pthread)
# the -L dirs and -l system libraries cargo reported (lld does not need them
# after the staticlib on the command line: it resolves archives in any order)
target_link_options(rampart-iroh PRIVATE "@${IROH_LINK_RSP}")

# ---- install: rampart's modules directory, as `make install` --------------
set(_rp_prefix "${RP_PATH}")
install(TARGETS rampart-iroh LIBRARY DESTINATION "${_rp_prefix}/modules")
# debug sections only, as rampart's own install does for its modules
if(CMAKE_STRIP)
  install(CODE "execute_process(COMMAND \"${CMAKE_STRIP}\" --strip-debug \"${_rp_prefix}/modules/rampart-iroh.so\")")
endif()
install(CODE "
  if(IS_DIRECTORY \"${_rp_prefix}/test\")
    file(INSTALL \"${CMAKE_SOURCE_DIR}/iroh-test.js\" DESTINATION \"${_rp_prefix}/test\")
  endif()
  if(IS_DIRECTORY \"${_rp_prefix}/licenses\")
    file(GLOB _lic \"${CMAKE_SOURCE_DIR}/licenses/*\")
    file(INSTALL \${_lic} DESTINATION \"${_rp_prefix}/licenses\")
  endif()")
