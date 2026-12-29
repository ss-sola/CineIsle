#include "audio_route_monitor.h"

#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/standard_method_codec.h>
#include <initguid.h>  // Define MMDevice property keys in this translation unit.
#include <mmdeviceapi.h>
#include <propsys.h>
#include <wrl/client.h>

#include <atomic>
#include <string>
#include <utility>

namespace {
using Microsoft::WRL::ComPtr;
using Value = flutter::EncodableValue;
using Sink = flutter::EventSink<Value>;
using Error = std::unique_ptr<flutter::StreamHandlerError<Value>>;

class Notifications final : public IMMNotificationClient {
 public:
  explicit Notifications(HWND window) : window_(window) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** out) override {
    if (!out) return E_POINTER;
    *out = nullptr;
    if (iid != __uuidof(IUnknown) && iid != __uuidof(IMMNotificationClient)) {
      return E_NOINTERFACE;
    }
    *out = static_cast<IMMNotificationClient*>(this);
    AddRef();
    return S_OK;
  }

  ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG remaining = --refs_;
    if (!remaining) delete this;
    return remaining;
  }

  HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(
      EDataFlow flow, ERole role, LPCWSTR) override {
    return flow == eRender && role == eMultimedia ? Changed() : S_OK;
  }
  HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR) override { return Changed(); }
  HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR) override { return Changed(); }
  HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR, DWORD) override {
    return Changed();
  }
  HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(
      LPCWSTR, const PROPERTYKEY key) override {
    return IsEqualPropertyKey(key, PKEY_AudioEndpoint_FormFactor) ? Changed()
                                                                 : S_OK;
  }

 private:
  HRESULT Changed() const {
    PostMessage(window_, AudioRouteMonitor::kChanged, 0, 0);
    return S_OK;
  }

  const HWND window_;
  std::atomic<ULONG> refs_{1};
};

std::wstring Id(IMMDevice* device) {
  LPWSTR value = nullptr;
  if (FAILED(device->GetId(&value)) || !value) return {};
  std::wstring id(value);
  CoTaskMemFree(value);
  return id;
}

// An unknown form factor must not turn a property read error into a pause.
enum class Output { kUnknown, kHeadphones, kOther };

Output Classify(IMMDevice* device) {
  ComPtr<IPropertyStore> properties;
  if (FAILED(device->OpenPropertyStore(STGM_READ, &properties))) {
    return Output::kUnknown;
  }
  PROPVARIANT value{};
  Output result = Output::kUnknown;
  if (SUCCEEDED(properties->GetValue(PKEY_AudioEndpoint_FormFactor, &value)) &&
      value.vt == VT_UI4) {
    result = (value.ulVal == Headphones || value.ulVal == Headset)
                 ? Output::kHeadphones
                 : Output::kOther;
  }
  PropVariantClear(&value);
  return result;
}
}  // namespace

struct AudioRouteMonitor::State {
  State(HWND hwnd, flutter::BinaryMessenger* messenger)
      : window(hwnd),
        channel(messenger, "cineisle/audio_route",
                &flutter::StandardMethodCodec::GetInstance()) {
    channel.SetStreamHandler(std::make_unique<flutter::StreamHandlerFunctions<Value>>(
        [this](const Value*, std::unique_ptr<Sink>&& events) -> Error {
          Stop();
          if (SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                         CLSCTX_INPROC_SERVER,
                                         IID_PPV_ARGS(&devices)))) {
            callback.Attach(new Notifications(window));
            if (SUCCEEDED(devices->RegisterEndpointNotificationCallback(
                    callback.Get()))) {
              sink = std::move(events);
              Refresh();
            } else {
              callback.Reset();
              devices.Reset();
            }
          }
          return nullptr;
        },
        [this](const Value*) -> Error {
          Stop();
          return nullptr;
        }));
  }

  ~State() {
    channel.SetStreamHandler(nullptr);
    Stop();
  }

  void Stop() {
    sink.reset();
    if (callback) {
      devices->UnregisterEndpointNotificationCallback(callback.Get());
      callback.Reset();
    }
    devices.Reset();
    headphones.clear();
    previous.clear();
  }

  bool Removed(const std::wstring& id) const {
    ComPtr<IMMDevice> device;
    const HRESULT result = devices->GetDevice(id.c_str(), &device);
    if (FAILED(result)) return result == HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
    DWORD flags = 0;
    return SUCCEEDED(device->GetState(&flags)) &&
           (flags & DEVICE_STATE_ACTIVE) == 0;
  }

  void Refresh() {
    if (!sink) return;
    ComPtr<IMMDevice> current;
    const HRESULT result = devices->GetDefaultAudioEndpoint(
        eRender, eMultimedia, &current);
    if (FAILED(result) && result != HRESULT_FROM_WIN32(ERROR_NOT_FOUND)) return;
    const std::wstring id = current ? Id(current.Get()) : std::wstring();
    if (current && id.empty()) return;
    const Output type = current ? Classify(current.Get()) : Output::kOther;

    // A default-route notification can precede the unplug notification.
    // Give the previous endpoint a short grace period without polling or
    // pausing just because the user picked another still-connected output.
    const ULONGLONG now = GetTickCount64();
    if (!previous.empty() && (now - changed_at > 2000 || previous == id)) {
      previous.clear();
    }
    if (!headphones.empty() && headphones != id) {
      previous = std::move(headphones);
      changed_at = now;
    }
    const bool lost = (!previous.empty() && Removed(previous)) ||
                      (id == headphones && !id.empty() && type == Output::kOther) ||
                      (current && id == headphones && Removed(id));
    if (lost) previous.clear();
    if (type == Output::kHeadphones && !(lost && headphones == id)) {
      headphones = id;
    } else if (type != Output::kUnknown || id != headphones) {
      headphones.clear();
    }
    if (lost) sink->Success(Value("disconnected"));
  }

  const HWND window;
  flutter::EventChannel<Value> channel;
  std::unique_ptr<Sink> sink;
  ComPtr<IMMDeviceEnumerator> devices;
  ComPtr<IMMNotificationClient> callback;
  std::wstring headphones;
  std::wstring previous;
  ULONGLONG changed_at = 0;
};

AudioRouteMonitor::AudioRouteMonitor(HWND window, flutter::BinaryMessenger* messenger)
    : state_(std::make_unique<State>(window, messenger)) {}

AudioRouteMonitor::~AudioRouteMonitor() = default;

void AudioRouteMonitor::Refresh() { state_->Refresh(); }
