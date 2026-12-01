import Foundation

/// The right hand's five effects, numbered by the finger count that picks them.
public enum HandEffect: Int, CaseIterable, Sendable, Codable {
  case filter = 1
  case space
  case unison
  case sparkle
  case grains

  public var title: String {
    switch self {
    case .filter: "Filter"
    case .space: "Space"
    case .unison: "Unison"
    case .sparkle: "Sparkle"
    case .grains: "Grains"
    }
  }

  public var blurb: String {
    switch self {
    case .filter: "dark ↔ bright"
    case .space: "reverb + shimmer"
    case .unison: "wide detuned stack"
    case .sparkle: "random notes from the chord"
    case .grains: "granular smear"
    }
  }

  /// What the right hand's openness (0 = fist, 1 = open) drives while this effect is set.
  /// The first macro is the primary one: its position is the effect's "amount".
  public func macros(_ settings: PlaySettings) -> [EffectMacro] {
    switch self {
    case .filter:
      [EffectMacro(settings.filterTarget == .mix ? .master(.filterCutoff) : .fx(.filterCutoff), 150...16000, .exponential)]
    case .space:
      [EffectMacro(.fx(.reverbMix), 0.1...0.6), EffectMacro(.fx(.reverbShimmer), 0...0.4)]
    case .unison:
      [EffectMacro(.synth(.unison), 0...1)]
    case .sparkle:
      [EffectMacro(.synth(.arpDensity), 0...1)]
    case .grains:
      [EffectMacro(.fx(.grainAmount), 0...1)]
    }
  }
}

public struct EffectMacro: Sendable, Equatable {
  public var destination: ParamRef
  public var range: ClosedRange<Float>
  public var curve: MappingCurve

  public init(_ destination: ParamRef, _ range: ClosedRange<Float>, _ curve: MappingCurve = .linear) {
    self.destination = destination
    self.range = range
    self.curve = curve
  }

  /// Parameter value → 0...1 position along this macro.
  public func amount(for value: Float) -> Float {
    let (low, high) = (range.lowerBound, range.upperBound)
    guard high > low else { return 0 }
    let clamped = min(max(value, low), high)
    let t = curve == .exponential && low > 0 ? log(clamped / low) / log(high / low) : (clamped - low) / (high - low)
    return min(max(t, 0), 1)
  }
}

public enum Scale: String, CaseIterable, Sendable, Codable {
  case major, minor, dorian, lydian, mixolydian

  public var title: String { rawValue.capitalized }

  /// Semitones of the seven scale degrees above the root.
  public var steps: [Int] {
    switch self {
    case .major: [0, 2, 4, 5, 7, 9, 11]
    case .minor: [0, 2, 3, 5, 7, 8, 10]
    case .dorian: [0, 2, 3, 5, 7, 9, 10]
    case .lydian: [0, 2, 4, 6, 7, 9, 11]
    case .mixolydian: [0, 2, 4, 5, 7, 9, 10]
    }
  }
}

public struct Key: Hashable, Sendable, Codable {
  /// Pitch class of the tonic, 0 = C … 11 = B.
  public var root: Int
  public var scale: Scale

  public init(root: Int = 0, scale: Scale = .major) {
    self.root = ((root % 12) + 12) % 12
    self.scale = scale
  }

  public static let rootNames = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

  public var name: String { "\(Self.rootNames[root]) \(scale.rawValue)" }
}

public struct Chord: Hashable, Sendable {
  /// Scale degree 1...7.
  public var degree: Int
  /// The finger count that plays it (1...5).
  public var finger: Int
  /// Roman numeral: upper case for major-third chords ("I", "IV"), lower case for minor ("ii"), "ø" suffix for half-diminished.
  public var roman: String
  /// Chord symbol, e.g. "Cmaj9", "Dm9", "Em7(11)", "G9".
  public var name: String
  /// Voiced MIDI notes, bass first.
  public var notes: [Int]
  /// The chord's pitch classes (0...11), root first — what Sparkle draws from.
  public var pitchClasses: [Int]

  public init(degree: Int, roman: String, name: String, notes: [Int], pitchClasses: [Int], finger: Int? = nil) {
    self.degree = degree
    self.finger = finger ?? degree
    self.roman = roman
    self.name = name
    self.notes = notes
    self.pitchClasses = pitchClasses
  }
}

public enum ChordChange: Hashable, Sendable {
  case play(Chord)
  case stop
}

public enum RightMode: String, Sendable, Codable {
  /// Palm toward the camera: openness sets the selected effect.
  case set
  /// Back of the hand toward the camera: finger count picks an effect.
  case menu
}

/// Everything the on-screen display needs about the hands' playing state.
public struct PlayHUD: Equatable, Sendable {
  /// The chord currently sounding from the left hand, if any.
  public var chord: Chord?
  /// The left hand's candidate count and 0...1 progress toward committing it (a stop, 0, uses the longer hold).
  public var leftCandidate: Int?
  public var leftProgress: Float
  public var rightMode: RightMode
  /// The effect the right hand sets.
  public var effect: HandEffect
  /// In the menu: the candidate count and 0...1 progress toward picking it.
  public var menuCandidate: Int?
  public var menuProgress: Float
  /// Picked in the menu; becomes `effect` when the palm turns back.
  public var menuChoice: HandEffect?
  /// The set effect is waiting to be grabbed: which way to move the hand.
  public var pickup: PickupDirection?

  public init(
    chord: Chord? = nil,
    leftCandidate: Int? = nil,
    leftProgress: Float = 0,
    rightMode: RightMode = .set,
    effect: HandEffect = .filter,
    menuCandidate: Int? = nil,
    menuProgress: Float = 0,
    menuChoice: HandEffect? = nil,
    pickup: PickupDirection? = nil
  ) {
    self.chord = chord
    self.leftCandidate = leftCandidate
    self.leftProgress = leftProgress
    self.rightMode = rightMode
    self.effect = effect
    self.menuCandidate = menuCandidate
    self.menuProgress = menuProgress
    self.menuChoice = menuChoice
    self.pickup = pickup
  }
}

public struct PlayOutput: Sendable {
  /// Parameter values to apply this frame.
  public var values: [ParamRef: Float]
  /// Set when the left hand committed a change this frame.
  public var chord: ChordChange?
  public var hud: PlayHUD

  public init(values: [ParamRef: Float] = [:], chord: ChordChange? = nil, hud: PlayHUD = PlayHUD()) {
    self.values = values
    self.chord = chord
    self.hud = hud
  }
}

public struct PlaySettings: Sendable, Codable, Equatable {
  public var key: Key
  public var voicing: Voicing
  public var filterTarget: FilterTarget
  public var sparkleMode: ArpMode
  public var sparkleRate: ArpRate

  public init(
    key: Key = Key(),
    voicing: Voicing = .clear,
    filterTarget: FilterTarget = .mix,
    sparkleMode: ArpMode = .upDown,
    sparkleRate: ArpRate = .sixteenth
  ) {
    self.key = key
    self.voicing = voicing
    self.filterTarget = filterTarget
    self.sparkleMode = sparkleMode
    self.sparkleRate = sparkleRate
  }

  public init(from decoder: Decoder) throws {
    let defaults = PlaySettings()
    let c = try decoder.container(keyedBy: CodingKeys.self)
    key = try c.decodeIfPresent(Key.self, forKey: .key) ?? defaults.key
    voicing = try c.decodeIfPresent(Voicing.self, forKey: .voicing) ?? defaults.voicing
    filterTarget = try c.decodeIfPresent(FilterTarget.self, forKey: .filterTarget) ?? defaults.filterTarget
    sparkleMode = try c.decodeIfPresent(ArpMode.self, forKey: .sparkleMode) ?? defaults.sparkleMode
    sparkleRate = try c.decodeIfPresent(ArpRate.self, forKey: .sparkleRate) ?? defaults.sparkleRate
  }
}
