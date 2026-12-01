import CoreMIDI
import Foundation
import ObliqueAUBridge
import ObliqueDSP

/// CoreMIDI client that connects every source (hot-plug aware). Incoming messages go
/// straight from the real-time receive block into the synth's ring; this class only
/// manages connections, on the main thread.
@MainActor
public final class MIDIInput {
  public private(set) var sourceNames: [String] = []
  public var onSourcesChanged: (([String]) -> Void)?

  private var client = MIDIClientRef()
  private var port = MIDIPortRef()
  private var connected: [MIDIEndpointRef: UInt32] = [:]
  private let releaseSource: (UInt32) -> Void

  init(synthRing: OpaquePointer, monitorRing: OpaquePointer, releaseSource: @escaping (UInt32) -> Void) {
    self.releaseSource = releaseSource
    let notify = Self.notifyBlock { [weak self] in
      Task { @MainActor in self?.refresh() }
    }
    guard MIDIClientCreateWithBlock("Oblique" as CFString, &client, notify) == noErr else { return }
    ObliqueCreateMIDIInputPort(client, "Oblique In" as CFString, synthRing, monitorRing, &port)
    refresh()
  }

  isolated deinit {
    MIDIPortDispose(port)
    MIDIClientDispose(client)
  }

  /// Built outside the main actor: CoreMIDI calls it on its own thread.
  nonisolated private static func notifyBlock(_ changed: @escaping @Sendable () -> Void) -> MIDINotifyBlock {
    { notification in
      let id = notification.pointee.messageID
      if id == .msgObjectAdded || id == .msgObjectRemoved { changed() }
    }
  }

  public func refresh() {
    var present: Set<MIDIEndpointRef> = []
    var names: [String] = []
    for index in 0..<MIDIGetNumberOfSources() {
      let source = MIDIGetSource(index)
      guard source != 0 else { continue }
      present.insert(source)
      names.append(Self.name(of: source))
      if connected[source] == nil, let id = nextSourceID() {
        MIDIPortConnectSource(port, source, UnsafeMutableRawPointer(bitPattern: UInt(id)))
        connected[source] = id
      }
    }
    for (source, id) in connected where !present.contains(source) {
      MIDIPortDisconnectSource(port, source)
      connected.removeValue(forKey: source)
      releaseSource(id)
    }
    if names != sourceNames {
      sourceNames = names
      onSourcesChanged?(names)
    }
  }

  /// MIDI devices get ids 0…28; 29 is the hands' chords, 30 the Audio Unit host, 31 the app.
  private func nextSourceID() -> UInt32? {
    let used = Set(connected.values)
    return (0..<OB_SOURCE_HANDS).first { !used.contains($0) }
  }

  static func name(of endpoint: MIDIEndpointRef) -> String {
    var name: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name)
    return name?.takeRetainedValue() as String? ?? "MIDI Device"
  }
}
