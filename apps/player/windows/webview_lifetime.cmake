# flutter_inappwebview_windows 0.6.0 keeps its compositor in a static COM
# pointer. Destroying that pointer at DLL unload, after the UI thread's COM
# apartment was released, crashes in dcomp/coremessaging on exit. Our runner
# owns just one Flutter engine. Release the compositor at manager teardown.
# Only the pinned source is patched, in the build tree, never in the pub cache.
function(cineisle_webview_lifetime target)
  if(NOT TARGET ${target})
    return()
  endif()
  get_target_property(root ${target} SOURCE_DIR)
  set(unit "in_app_webview/in_app_webview_manager.cpp")
  if(NOT EXISTS "${root}/${unit}")
    return()
  endif()
  file(READ "${root}/${unit}" source)
  string(REPLACE "\r\n" "\n" source "${source}")
  string(SHA256 digest "${source}")
  if(NOT digest STREQUAL "bf4f6f8041841af9923d20b08c3782159a3c7f5cc9e8fdb6ac8dbea57ac5b02d")
    message(STATUS "WebView manager version changed; skipping 0.6.0 lifetime fix")
    return()
  endif()
  get_target_property(units ${target} SOURCES)
  list(FILTER units EXCLUDE REGEX "(^|/)in_app_webview/in_app_webview_manager\\.cpp$")
  set(output "${CMAKE_CURRENT_BINARY_DIR}/cineisle_webview_manager.cpp")
  string(REPLACE "    windowWebViews.clear();" [=[    windowWebViews.clear();
    // Modified by CineIsle for single-engine Windows runner shutdown.
    valid_ = false;
    compositor_ = nullptr;
    graphics_context_.reset();
    dispatcher_queue_controller_ = nullptr;
    rohelper_.reset();]=] source "${source}")
  # Sources must exist at configure time even on the first clean build.
  file(WRITE "${output}.in" "${source}")
  configure_file("${output}.in" "${output}" COPYONLY)
  list(APPEND units "${output}")
  set_property(TARGET ${target} PROPERTY SOURCES "${units}")
  target_include_directories(${target} PRIVATE "${root}/in_app_webview")
  message(STATUS "Applied CineIsle WebView compositor lifetime fix")
endfunction()

cineisle_webview_lifetime(flutter_inappwebview_windows_plugin)
