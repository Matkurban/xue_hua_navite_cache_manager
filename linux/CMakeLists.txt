# The Flutter tooling requires that developers have CMake 3.10 or later
# installed. You should not increase this version, as doing so will cause
# the plugin to fail to compile for some customers of the plugin.
cmake_minimum_required(VERSION 3.10)

# Project-level configuration.
set(PROJECT_NAME "xue_hua_navite_cache_manager")
project(${PROJECT_NAME} LANGUAGES CXX)

# This value is used when generating builds using this plugin, so it must
# not be changed.
set(PLUGIN_NAME "xue_hua_navite_cache_manager_plugin")

# Any new source files that you add to the plugin should be added here.
list(APPEND PLUGIN_SOURCES
  "messages.g.cc"
  "messages.g.h"
  "src/config/config_snapshot.h"
  "src/model/chunk_spec.h"
  "src/model/content_range_info.h"
  "src/model/curl_stream_result.h"
  "src/model/download_outcome.cc"
  "src/model/download_outcome.h"
  "src/model/download_request.cc"
  "src/model/download_request.h"
  "src/model/http_header_meta.h"
  "src/model/linux_cache_record.cc"
  "src/model/linux_cache_record.h"
  "src/model/partial_checkpoint.cc"
  "src/model/partial_checkpoint.h"
  "src/download/chunked_download_engine.cc"
  "src/download/chunked_download_engine.h"
  "src/download/chunked_run_result.h"
  "src/download/connection_semaphore.cc"
  "src/download/connection_semaphore.h"
  "src/download/connection_semaphore_guard.h"
  "src/download/download_control.cc"
  "src/download/download_control.h"
  "src/download/in_flight_download.h"
  "src/download/pending_download_request.h"
  "src/download/speed_tracker.cc"
  "src/download/speed_tracker.h"
  "src/download/worker_pool.cc"
  "src/download/worker_pool.h"
  "src/storage/cache_stats_snapshot.h"
  "src/storage/cache_storage_index.cc"
  "src/storage/cache_storage_index.h"
  "src/storage/lookup_for_download_result.h"
  "src/storage/persist_coordinator.cc"
  "src/storage/persist_coordinator.h"
  "src/storage/put_operation_result.h"
  "src/plugin/main_callback_task.h"
  "src/plugin/prefetch_state.h"
  "src/plugin/progress_payload.h"
  "src/util/cache_utils.cc"
  "src/util/cache_utils.h"
  "xue_hua_navite_cache_manager_plugin.cc"
)

# Define the plugin library target. Its name must not be changed (see comment
# on PLUGIN_NAME above).
add_library(${PLUGIN_NAME} SHARED
  ${PLUGIN_SOURCES}
)

# Apply a standard set of build settings that are configured in the
# application-level CMakeLists.txt. This can be removed for plugins that want
# full control over build settings.
apply_standard_settings(${PLUGIN_NAME})

# Symbols are hidden by default to reduce the chance of accidental conflicts
# between plugins. This should not be removed; any symbols that should be
# exported should be explicitly exported with the FLUTTER_PLUGIN_EXPORT macro.
set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

# Source include directories and library dependencies. Add any plugin-specific
# dependencies here.
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)

# List of absolute paths to libraries that should be bundled with the plugin.
# This list could contain prebuilt libraries, or libraries created by an
# external build triggered from this build file.
set(xue_hua_navite_cache_manager_bundled_libraries
  ""
  PARENT_SCOPE
)

# === Tests ===
# These unit tests can be run from a terminal after building the example.

# Only enable test builds when building the example (which sets this variable)
# so that plugin clients aren't building the tests.
if (${include_${PROJECT_NAME}_tests})
if(${CMAKE_VERSION} VERSION_LESS "3.11.0")
message("Unit tests require CMake 3.11.0 or later")
else()
set(TEST_RUNNER "${PROJECT_NAME}_test")
enable_testing()

# Add the Google Test dependency.
include(FetchContent)
# googletest 1.11.0 is incompatible with CMake 4.x (requires <3.5).
# Pin a release that declares cmake_minimum_required >= 3.5.
FetchContent_Declare(
  googletest
  URL https://github.com/google/googletest/archive/refs/tags/v1.15.2.zip
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE
)
# Prevent overriding the parent project's compiler/linker settings
set(gtest_force_shared_crt ON CACHE BOOL "" FORCE)
# Disable install commands for gtest so it doesn't end up in the bundle.
set(INSTALL_GTEST OFF CACHE BOOL "Disable installation of googletest" FORCE)

FetchContent_MakeAvailable(googletest)

# The plugin's exported API is not very useful for unit testing, so build the
# sources directly into the test binary rather than using the shared library.
add_executable(${TEST_RUNNER}
  test/xue_hua_navite_cache_manager_plugin_test.cc
  ${PLUGIN_SOURCES}
)
apply_standard_settings(${TEST_RUNNER})
target_include_directories(${TEST_RUNNER} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(${TEST_RUNNER} PRIVATE flutter)
target_link_libraries(${TEST_RUNNER} PRIVATE PkgConfig::GTK)
target_link_libraries(${TEST_RUNNER} PRIVATE gtest_main gmock)

# Enable automatic test discovery.
include(GoogleTest)
gtest_discover_tests(${TEST_RUNNER})

endif()  # CMake version check
endif()  # include_${PROJECT_NAME}_tests