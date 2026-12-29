# connectivity_plus 6.1.5 keeps a COM network manager until engine teardown.
# Use its same adapter query with a short-lived manager on Windows. The Dart
# controller polls this method locally and needs no long-lived event channel.
# Leave the Flutter SDK, plugin cache and all other platforms untouched.
function(cineisle_connectivity_lifetime target)
  if(NOT TARGET ${target})
    return()
  endif()
  get_target_property(root ${target} SOURCE_DIR)
  set(unit "connectivity_plus_plugin.cpp")
  if(NOT EXISTS "${root}/${unit}")
    return()
  endif()
  file(READ "${root}/${unit}" source)
  string(REPLACE "\r\n" "\n" source "${source}")
  string(SHA256 digest "${source}")
  if(NOT digest STREQUAL "c27116b315144cae6a994013fc3cc4020430fe8c4a61f04ec2e64f67f59f380e")
    message(STATUS "Connectivity plugin changed, skipping 6.1.5 lifetime fix")
    return()
  endif()
  get_target_property(units ${target} SOURCES)
  list(FILTER units EXCLUDE REGEX "(^|/)connectivity_plus_plugin\\.cpp$")
  list(APPEND units "${CMAKE_CURRENT_SOURCE_DIR}/connectivity_check.cpp")
  set_property(TARGET ${target} PROPERTY SOURCES "${units}")
  target_include_directories(${target} PRIVATE "${root}")
  message(STATUS "Applied CineIsle connectivity manager lifetime fix")
endfunction()

cineisle_connectivity_lifetime(connectivity_plus_plugin)
