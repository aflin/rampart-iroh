# cargo_build.cmake -- run from CMakeLists.txt's cargo step (cmake -P).
#
# Builds the iroh_libevent staticlib and writes a linker response file with
# what the C link needs besides it: the system libraries std and the crates
# link (rustc's native-static-libs) and the directories of the import
# libraries some crates bring along (windows-targets' windows.0.52.0.a and
# the like, which live in cargo's registry).
#
# In:  CARGO, SRC (crate dir), TARGET_DIR, RSP (output response file)

execute_process(
  COMMAND "${CARGO}" rustc --release --locked --lib --crate-type staticlib
          --target-dir "${TARGET_DIR}" --message-format=json
          -- --print native-static-libs
  WORKING_DIRECTORY "${SRC}"
  OUTPUT_VARIABLE out
  RESULT_VARIABLE res)

# compiler messages come as JSON; show the human-readable form
string(REGEX MATCHALL "\"rendered\":\"([^\"\\\\]|\\\\.)*\"" rendered "${out}")
foreach(r IN LISTS rendered)
  string(REGEX REPLACE "^\"rendered\":\"" "" r "${r}")
  string(REGEX REPLACE "\"$" "" r "${r}")
  if(r MATCHES "^note: (native-static-libs|link against the following native artifacts)")
    continue()
  endif()
  string(REPLACE "\\n" "\n" r "${r}")
  string(REPLACE "\\\"" "\"" r "${r}")
  string(REPLACE "\\\\" "\\" r "${r}")
  message("${r}")
endforeach()
if(NOT res EQUAL 0)
  message(FATAL_ERROR "cargo build failed")
endif()

# -L: every build script's linked_paths ("native=C:\\...")
set(args "")
string(REGEX MATCHALL "\"linked_paths\":\\[[^]]*\\]" lp "${out}")
foreach(group IN LISTS lp)
  string(REGEX MATCHALL "\"[a-z]+=([^\"\\\\]|\\\\.)*\"" paths "${group}")
  foreach(p IN LISTS paths)
    string(REGEX REPLACE "^\"[a-z]+=" "" p "${p}")
    string(REGEX REPLACE "\"$" "" p "${p}")
    string(REPLACE "\\\\" "/" p "${p}")
    list(APPEND args "-L\"${p}\"")
  endforeach()
endforeach()
list(REMOVE_DUPLICATES args)

# -l: rustc prints native-static-libs only when it compiles the crate, so
# keep the previous file when the library was up to date
if(out MATCHES "native-static-libs: ([^\"\\\\]*)")
  string(STRIP "${CMAKE_MATCH_1}" libs)
  string(REPLACE " " ";" libs "${libs}")
  list(APPEND args ${libs})
  list(JOIN args "\n" body)
  file(WRITE "${RSP}.tmp" "${body}\n")
  file(COPY_FILE "${RSP}.tmp" "${RSP}" ONLY_IF_DIFFERENT)
  file(REMOVE "${RSP}.tmp")
elseif(NOT EXISTS "${RSP}")
  # up to date but no response file (deleted): force the crate to recompile
  file(TOUCH "${SRC}/src/lib.rs")
  message(FATAL_ERROR "link flags unknown; touched src/lib.rs -- build again")
endif()
