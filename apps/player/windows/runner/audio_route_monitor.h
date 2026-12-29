#ifndef RUNNER_AUDIO_ROUTE_MONITOR_H_
#define RUNNER_AUDIO_ROUTE_MONITOR_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

#include <memory>

// The platform thread owns the channel and all MMDevice operations. Windows
// may call IMMNotificationClient on an arbitrary thread, so it only posts a
// notification to this window.
class AudioRouteMonitor {
 public:
  static constexpr UINT kChanged = WM_APP + 0x4c2;
  AudioRouteMonitor(HWND window, flutter::BinaryMessenger* messenger);
  ~AudioRouteMonitor();
  void Refresh();

 private:
  struct State;
  std::unique_ptr<State> state_;
};

#endif  // RUNNER_AUDIO_ROUTE_MONITOR_H_
