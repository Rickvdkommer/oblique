/// The Mac keyboard as an instrument, in GarageBand's musical-typing layout:
/// A W S E D F T G Y H U J K O L P ; ' play C up to the F an octave higher, Z/X shift
/// octaves, C/V step the velocity. Space starts/stops the groove, 1–6 toggle its layers,
/// Tab taps Hold, Return toggles Freeze, Esc is panic.
/// Key codes are physical positions, so it works the same on any keyboard layout.
public struct MusicalTyping: Sendable {
  public enum Event: Equatable, Sendable {
    case noteOn(note: Int, velocity: Int)
    case noteOff(note: Int)
    case holdTap
    case freezeToggle
    case transportToggle
    case layerToggle(GrooveLayer)
    case panic
  }

  public static let noteKeys: [UInt16: Int] = [
    0: 0, 13: 1, 1: 2, 14: 3, 2: 4, 3: 5, 17: 6, 5: 7, 16: 8, 4: 9, 32: 10, 38: 11,
    40: 12, 31: 13, 37: 14, 35: 15, 41: 16, 39: 17,
  ]

  public static let labels = ["A", "W", "S", "E", "D", "F", "T", "G", "Y", "H", "U", "J", "K", "O", "L", "P", ";", "'"]
  public static let velocities = [30, 50, 70, 90, 110, 127]
  public static let octaves = 1...7

  static let octaveDownKey: UInt16 = 6
  static let octaveUpKey: UInt16 = 7
  static let velocityDownKey: UInt16 = 8
  static let velocityUpKey: UInt16 = 9
  static let spaceKey: UInt16 = 49
  static let tabKey: UInt16 = 48
  static let returnKey: UInt16 = 36
  static let escapeKey: UInt16 = 53
  /// The number keys 1–6 (top row), one per groove layer.
  static let layerKeys: [UInt16: GrooveLayer] = [18: .kick, 19: .clap, 20: .hats, 21: .shaker, 23: .perc, 22: .bass]

  public private(set) var octave: Int
  private var velocityIndex: Int
  private var held: [UInt16: Int] = [:]

  public init(octave: Int = 3, velocity: Int = 90) {
    self.octave = min(max(octave, Self.octaves.lowerBound), Self.octaves.upperBound)
    velocityIndex = Self.velocities.firstIndex { $0 >= velocity } ?? Self.velocities.count - 1
  }

  public var velocity: Int { Self.velocities[velocityIndex] }

  /// MIDI note of the A key.
  public var baseNote: Int { (octave + 1) * 12 }

  /// The key that plays `note` at the current octave, if any.
  public func label(for note: Int) -> String? {
    let offset = note - baseNote
    return Self.labels.indices.contains(offset) ? Self.labels[offset] : nil
  }

  /// Events for a key press, or nil when the key isn't part of musical typing.
  public mutating func keyDown(_ code: UInt16, isRepeat: Bool) -> [Event]? {
    switch code {
    case Self.spaceKey:
      return isRepeat ? [] : [.transportToggle]
    case Self.tabKey:
      return isRepeat ? [] : [.holdTap]
    case Self.returnKey:
      return isRepeat ? [] : [.freezeToggle]
    case Self.escapeKey:
      held.removeAll()
      return [.panic]
    case Self.octaveDownKey, Self.octaveUpKey:
      if !isRepeat {
        octave = min(max(octave + (code == Self.octaveUpKey ? 1 : -1), Self.octaves.lowerBound), Self.octaves.upperBound)
      }
      return []
    case Self.velocityDownKey, Self.velocityUpKey:
      if !isRepeat {
        velocityIndex = min(max(velocityIndex + (code == Self.velocityUpKey ? 1 : -1), 0), Self.velocities.count - 1)
      }
      return []
    default:
      if let layer = Self.layerKeys[code] { return isRepeat ? [] : [.layerToggle(layer)] }
      guard let offset = Self.noteKeys[code] else { return nil }
      guard !isRepeat, held[code] == nil else { return [] }
      let note = min(baseNote + offset, 127)
      let alreadySounding = held.values.contains(note)
      held[code] = note
      return alreadySounding ? [] : [.noteOn(note: note, velocity: velocity)]
    }
  }

  /// Events for a key release, or nil when the key isn't part of musical typing.
  public mutating func keyUp(_ code: UInt16) -> [Event]? {
    if let note = held.removeValue(forKey: code) {
      return held.values.contains(note) ? [] : [.noteOff(note: note)]
    }
    let controls = [Self.spaceKey, Self.tabKey, Self.returnKey, Self.escapeKey, Self.octaveDownKey, Self.octaveUpKey, Self.velocityDownKey, Self.velocityUpKey]
    return Self.noteKeys[code] != nil || Self.layerKeys[code] != nil || controls.contains(code) ? [] : nil
  }

  /// Releases every key still down, for when key-ups can't arrive (the app lost focus).
  public mutating func releaseAll() -> [Event] {
    defer { held.removeAll() }
    return Set(held.values).sorted().map { .noteOff(note: $0) }
  }
}
