// The app calls checkConnectivity on Windows. Acquire and release NLM on
// the platform thread within one method call, before native video teardown.
#include <vector>

#include "include/connectivity_plus/network_manager.h"
#include "include/connectivity_plus/connectivity_plus_windows_plugin.h"

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>

namespace {
std::string Label(ConnectivityType kind) {
  switch (kind) {
    case ConnectivityType::WiFi:
      return "wifi";
    case ConnectivityType::Ethernet:
      return "ethernet";
    case ConnectivityType::VPN:
      return "vpn";
    case ConnectivityType::Other:
      return "other";
    default:
      return "none";
  }
}

flutter::EncodableList CheckAdapters() {
  NetworkManager local;
  flutter::EncodableList result;
  if (local.Init()) {
    for (auto type : local.GetConnectivityTypes()) {
      result.emplace_back(Label(type));
    }
  }
  if (result.empty()) result.emplace_back(std::string("none"));
  return result;
}
}  // namespace

void ConnectivityPlusWindowsPluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef handle) {
  auto* registrar = flutter::PluginRegistrarManager::GetInstance()
                        ->GetRegistrar<flutter::PluginRegistrarWindows>(handle);
  flutter::MethodChannel<flutter::EncodableValue> channel(
      registrar->messenger(), "dev.fluttercommunity.plus/connectivity",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([](const auto& call, auto reply) {
    if (call.method_name() != "check") {
      reply->NotImplemented();
      return;
    }
    reply->Success(flutter::EncodableValue(CheckAdapters()));
  });
}
