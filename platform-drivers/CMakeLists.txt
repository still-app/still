cmake_minimum_required(VERSION 3.16)
project(still_platform_drivers LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
include(CTest)
if(BUILD_TESTING)
  add_executable(still-driver-json-test tests/json_snapshot_test.cpp)
  add_test(NAME snapshot-json COMMAND still-driver-json-test)
endif()
if(WIN32)
  set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
  add_executable(still-platform-driver windows/driver.cpp)
  target_compile_definitions(still-platform-driver PRIVATE UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN)
  target_link_libraries(still-platform-driver PRIVATE ole32 shell32 user32)
  if(MSVC)
    target_compile_options(still-platform-driver PRIVATE /W4 /WX /utf-8)
    # A redirected CLI protocol without a console flashing on each operation.
    target_link_options(still-platform-driver PRIVATE /SUBSYSTEM:WINDOWS /ENTRY:wmainCRTStartup)
  endif()
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
  find_package(PkgConfig REQUIRED)
  pkg_check_modules(DESKTOP REQUIRED IMPORTED_TARGET gtk+-3.0 xrandr wayland-client)
  pkg_get_variable(WAYLAND_PROTOCOLS_DIR wayland-protocols pkgdatadir)
  find_program(WAYLAND_SCANNER wayland-scanner REQUIRED)
  set(PROTOCOL_XML "${WAYLAND_PROTOCOLS_DIR}/unstable/xdg-output/xdg-output-unstable-v1.xml")
  add_custom_command(
    OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/xdg-output-client-protocol.h" "${CMAKE_CURRENT_BINARY_DIR}/xdg-output-protocol.c"
    COMMAND ${WAYLAND_SCANNER} client-header ${PROTOCOL_XML} "${CMAKE_CURRENT_BINARY_DIR}/xdg-output-client-protocol.h"
    COMMAND ${WAYLAND_SCANNER} private-code ${PROTOCOL_XML} "${CMAKE_CURRENT_BINARY_DIR}/xdg-output-protocol.c"
    DEPENDS ${PROTOCOL_XML})
  add_executable(still-platform-driver linux/driver.cpp linux/monitor_identity.cc
    "${CMAKE_CURRENT_BINARY_DIR}/xdg-output-protocol.c")
  target_include_directories(still-platform-driver PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
  target_link_libraries(still-platform-driver PRIVATE PkgConfig::DESKTOP)
  target_compile_options(still-platform-driver PRIVATE -Wall -Wextra -Werror)
  if(BUILD_TESTING)
    add_executable(still-linux-backend-protocol-test linux/tests/backend_protocol_test.cpp)
    target_link_libraries(still-linux-backend-protocol-test PRIVATE PkgConfig::DESKTOP)
    target_compile_options(still-linux-backend-protocol-test PRIVATE -Wall -Wextra -Werror)
    add_test(NAME linux-backend-protocol COMMAND still-linux-backend-protocol-test
      "${CMAKE_CURRENT_BINARY_DIR}/backend-protocol-fixtures")
    find_program(DBUS_RUN_SESSION_EXECUTABLE dbus-run-session)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(DBUS_RUN_SESSION_EXECUTABLE AND Python3_Interpreter_FOUND)
      execute_process(COMMAND "${Python3_EXECUTABLE}" -c "from gi.repository import Gio, GLib"
        RESULT_VARIABLE STILL_PYTHON_GIO_RESULT OUTPUT_QUIET ERROR_QUIET)
      if(STILL_PYTHON_GIO_RESULT EQUAL 0)
        add_test(NAME linux-wallpaper-portal COMMAND "${DBUS_RUN_SESSION_EXECUTABLE}"
          "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/linux/tests/portal_protocol_test.py"
          "$<TARGET_FILE:still-platform-driver>" "${CMAKE_CURRENT_BINARY_DIR}/portal-fixtures/input.png"
          "${CMAKE_CURRENT_BINARY_DIR}/portal-fixtures")
      endif()
    endif()
  endif()
else()
  message(FATAL_ERROR "macOS uses its packaged JXA driver; no compiler is needed")
endif()
