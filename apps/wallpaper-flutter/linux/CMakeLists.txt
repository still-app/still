# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "still_desktop")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "com.still.app.still_desktop")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Keep the SDK immutable. Link/install the matching fixed Linux embedder only.
if(NOT CMAKE_BUILD_TYPE STREQUAL "Release")
  message(FATAL_ERROR "The pinned Flutter Linux overlay uses Release AOT. Build with --release; Debug/Profile require matching verified runtime overlays.")
endif()
set(STILL_FLUTTER_LINUX_OVERLAY "$ENV{STILL_FLUTTER_LINUX_OVERLAY}" CACHE PATH
  "Pinned Flutter Linux engine overlay produced by scripts/build_linux_flutter.py")
if(NOT EXISTS "${STILL_FLUTTER_LINUX_OVERLAY}/flutter_linux/fl_engine.h")
  message(FATAL_ERROR "Build the pinned Linux engine with scripts/build_linux_flutter.py and set STILL_FLUTTER_LINUX_OVERLAY to its overlay directory; see dependencies/flutter-linux/README.md")
endif()
find_program(STILL_PYTHON_EXECUTABLE NAMES python3 python)
if(NOT STILL_PYTHON_EXECUTABLE)
  message(FATAL_ERROR "Python 3 is required to verify the pinned Flutter Linux overlay")
endif()
execute_process(COMMAND "${STILL_PYTHON_EXECUTABLE}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../../../scripts/build_linux_flutter.py"
  --verify-overlay "${STILL_FLUTTER_LINUX_OVERLAY}"
  RESULT_VARIABLE STILL_ENGINE_VERIFY_RESULT)
if(NOT STILL_ENGINE_VERIFY_RESULT EQUAL 0)
  message(FATAL_ERROR "The pinned Flutter Linux engine overlay failed verification")
endif()
get_target_property(STILL_FLUTTER_LINK_LIBRARIES flutter INTERFACE_LINK_LIBRARIES)
list(REMOVE_ITEM STILL_FLUTTER_LINK_LIBRARIES "${FLUTTER_LIBRARY}")
set(FLUTTER_LIBRARY "${STILL_FLUTTER_LINUX_OVERLAY}/lib/libflutter_linux_gtk.so")
set_property(TARGET flutter PROPERTY INTERFACE_LINK_LIBRARIES "${FLUTTER_LIBRARY};${STILL_FLUTTER_LINK_LIBRARIES}")
target_include_directories(flutter BEFORE INTERFACE "${STILL_FLUTTER_LINUX_OVERLAY}")

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Build the narrow Rust/SQLite bridge as a side-by-side portable library. It
# contains no source plugin implementation; plugins remain external packages.
find_program(CARGO_EXECUTABLE cargo)
if(NOT CARGO_EXECUTABLE)
  message(FATAL_ERROR "cargo is required to build Still's core bridge")
endif()
get_filename_component(STILL_WORKSPACE_ROOT
  "${CMAKE_CURRENT_SOURCE_DIR}/../../.." ABSOLUTE)
if(CMAKE_BUILD_TYPE MATCHES "Debug")
  set(STILL_RUST_PROFILE "debug")
  set(STILL_RUST_FLAGS "")
else()
  set(STILL_RUST_PROFILE "release")
  set(STILL_RUST_FLAGS "--release")
endif()
set(STILL_CORE_LIBRARY
  "${STILL_WORKSPACE_ROOT}/target/${STILL_RUST_PROFILE}/libwallpaper_flutter_bridge.so")
file(GLOB_RECURSE STILL_CORE_SOURCES CONFIGURE_DEPENDS
  "${STILL_WORKSPACE_ROOT}/crates/wallpaper-flutter-bridge/src/*.rs"
  "${STILL_WORKSPACE_ROOT}/crates/wallpaper-core/src/*.rs"
  "${STILL_WORKSPACE_ROOT}/crates/wallpaper-plugin-registry/src/*.rs"
  "${STILL_WORKSPACE_ROOT}/crates/wallpaper-plugin-sdk/src/*.rs"
  "${STILL_WORKSPACE_ROOT}/crates/wallpaper-source-host/src/*.rs"
  "${STILL_WORKSPACE_ROOT}/crates/*/Cargo.toml"
  "${STILL_WORKSPACE_ROOT}/crates/wallpaper-storage/src/*.rs"
  "${STILL_WORKSPACE_ROOT}/crates/wallpaper-storage/migrations/*.sql")
add_custom_command(
  OUTPUT "${STILL_CORE_LIBRARY}"
  COMMAND "${CARGO_EXECUTABLE}" build -p wallpaper-flutter-bridge ${STILL_RUST_FLAGS}
  WORKING_DIRECTORY "${STILL_WORKSPACE_ROOT}"
  DEPENDS ${STILL_CORE_SOURCES}
          "${STILL_WORKSPACE_ROOT}/Cargo.toml"
          "${STILL_WORKSPACE_ROOT}/Cargo.lock"
  VERBATIM)
add_custom_target(still_core_bridge ALL DEPENDS "${STILL_CORE_LIBRARY}")
add_dependencies(${BINARY_NAME} still_core_bridge)

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES
  "${STILL_WORKSPACE_ROOT}/LICENSE"
  "${STILL_WORKSPACE_ROOT}/THIRD_PARTY_NOTICES.txt"
  DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)
install(FILES
  "${STILL_FLUTTER_LINUX_OVERLAY}/LICENSE.flutter"
  "${STILL_FLUTTER_LINUX_OVERLAY}/LICENSE.engine"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/licenses" COMPONENT Runtime)

install(FILES "${STILL_CORE_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()
