import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var audioChannel: FlutterEventChannel?
  private let audioRoutes = AudioRouteEvents()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterEventChannel(
      name: "cineisle/audio_route",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setStreamHandler(audioRoutes)
    audioChannel = channel
  }
}

/// Use the previous route reported by iOS; reconnects and profile changes
/// must not start a paused video. Only a loss event leaves the native layer.
private final class AudioRouteEvents: NSObject, FlutterStreamHandler {
  private var observer: NSObjectProtocol?
  private var send: FlutterEventSink?

  func onListen(withArguments arguments: Any?,
                eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    stop()
    send = events
    let session = AVAudioSession.sharedInstance()
    observer = NotificationCenter.default.addObserver(
      forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
    ) { [weak self] notice in
      guard let info = notice.userInfo,
            let value = info[AVAudioSessionRouteChangeReasonKey] as? NSNumber,
            value.uintValue == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
            let previous = info[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
      else { return }
      let outputs = session.currentRoute.outputs
      let wasRemoved = previous.outputs.contains { old in
        switch old.portType {
        case .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio:
          return !outputs.contains { $0.uid == old.uid }
        default:
          return false
        }
      }
      if wasRemoved { self?.send?("disconnected") }
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stop()
    return nil
  }

  private func stop() {
    if let observer = observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    send = nil
  }

  deinit { stop() }
}
