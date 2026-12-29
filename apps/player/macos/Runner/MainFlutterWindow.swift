import Cocoa
import CoreAudio
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var audioChannel: FlutterEventChannel?
  private let audioRoutes = AudioRouteEvents()

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterEventChannel(
      name: "cineisle/audio_route",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setStreamHandler(audioRoutes)
    audioChannel = channel
    super.awakeFromNib()
  }
}

// Core Audio reports both changes to the default output and changes to a
// built-in port whose device ID remains the same after a wired unplug.
private final class AudioRouteEvents: NSObject, FlutterStreamHandler {
  private let system = AudioObjectID(kAudioObjectSystemObject)
  private let output = kAudioDevicePropertyScopeOutput
  private var send: FlutterEventSink?
  private var observations: [(AudioObjectID, AudioObjectPropertyAddress)] = []
  private var current: AudioDeviceID?
  private var headphones: AudioDeviceID?
  private var previous: (id: AudioDeviceID, time: TimeInterval)?
  private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
    self?.refresh()
  }

  func onListen(withArguments arguments: Any?,
                eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    stop()
    send = events
    observe(system, kAudioHardwarePropertyDefaultOutputDevice)
    observe(system, kAudioHardwarePropertyDevices)
    refresh()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stop()
    return nil
  }

  private func observe(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
    var address = AudioObjectPropertyAddress(
      mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    if AudioObjectHasProperty(id, &address),
       AudioObjectAddPropertyListenerBlock(id, &address, .main, listener) == noErr {
      observations.append((id, address))
    }
  }

  private func removeObservers(for device: AudioObjectID? = nil) {
    observations.removeAll { entry in
      if let device = device, entry.0 != device { return false }
      var address = entry.1
      AudioObjectRemovePropertyListenerBlock(entry.0, &address, .main, listener)
      return true
    }
  }

  private func values(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                      _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
    -> [UInt32]? {
    var address = AudioObjectPropertyAddress(
      mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr
    else { return nil }
    if size == 0 { return [] }
    let stride = MemoryLayout<UInt32>.stride
    guard Int(size) % stride == 0 else { return nil }
    var list = [UInt32](repeating: 0, count: Int(size) / stride)
    let status = list.withUnsafeMutableBytes { bytes in
      AudioObjectGetPropertyData(id, &address, 0, nil, &size, bytes.baseAddress!)
    }
    guard status == noErr else { return nil }
    return Array(list.prefix(Int(size) / stride))
  }

  private func isHeadphone(_ id: AudioDeviceID) -> Bool? {
    let transport = values(id, kAudioDevicePropertyTransportType)?.first
    if transport == kAudioDeviceTransportTypeBluetooth ||
       transport == kAudioDeviceTransportTypeBluetoothLE { return true }
    // Core Audio's 'hdpn' data source is independent of the system language.
    let source = values(id, kAudioDevicePropertyDataSource, output)?.first
    if source == 0x6864706e { return true }
    let streams = values(id, kAudioDevicePropertyStreams, output) ?? []
    let terminals = streams.compactMap { values($0, kAudioStreamPropertyTerminalType)?.first }
    if terminals.contains(kAudioStreamTerminalTypeHeadphones) {
      return values(id, kAudioDevicePropertyJackIsConnected, output)?.first != 0
    }
    return source == nil && terminals.isEmpty ? nil : false
  }

  private func removed(_ id: AudioDeviceID) -> Bool {
    if values(id, kAudioDevicePropertyDeviceIsAlive)?.first == 0 { return true }
    return values(system, kAudioHardwarePropertyDevices)?.contains(id) == false
  }

  private func refresh() {
    guard send != nil,
          let id = values(system, kAudioHardwarePropertyDefaultOutputDevice)?.first
    else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if let old = previous, old.id == id || now - old.time > 2 { previous = nil }
    if current != id {
      if let old = current { removeObservers(for: old) }
      if let old = headphones { previous = (old, now) }
      current = id
      headphones = nil
      if id != kAudioObjectUnknown {
        observe(id, kAudioDevicePropertyDeviceIsAlive)
        observe(id, kAudioDevicePropertyDataSource, output)
        observe(id, kAudioDevicePropertyJackIsConnected, output)
      }
    }
    let wasRemoved = previous.map { removed($0.id) } ?? false
    let stillConnected = id != kAudioObjectUnknown && !removed(id)
    let type = stillConnected ? isHeadphone(id) : false
    let lost = wasRemoved || (headphones == id && type == false)
    if let type = type { headphones = type ? id : nil }
    if lost {
      previous = nil
      send?("disconnected")
    }
  }

  private func stop() {
    send = nil
    removeObservers()
    current = nil
    headphones = nil
    previous = nil
  }

  deinit { stop() }
}
