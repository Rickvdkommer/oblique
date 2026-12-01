/// The groove's six layers, in the order of the OB_GROOVE_LAYER_* enum in ObliqueDSP.h.
public enum GrooveLayer: Int, CaseIterable, Sendable, Codable {
  case kick = 0
  case clap
  case hats
  case shaker
  case perc
  case bass

  public var title: String {
    switch self {
    case .kick: "Kick"
    case .clap: "Clap"
    case .hats: "Hats"
    case .shaker: "Shaker"
    case .perc: "Perc"
    case .bass: "Bass"
    }
  }
}

/// When a new left-hand chord sounds while the groove runs (raw values match OB_TIMING_*).
public enum ChordTiming: Int, CaseIterable, Sendable, Codable {
  case free = 0
  case beat = 1
  case bar = 2

  public var title: String {
    switch self {
    case .free: "Free"
    case .beat: "Beat"
    case .bar: "Bar"
    }
  }
}

/// What the right hand's Filter sweeps.
public enum FilterTarget: String, CaseIterable, Sendable, Codable {
  /// The whole mix, drums included (a DJ-style low-pass).
  case mix
  /// Only the pads and Sparkle (before the echo and reverb).
  case pads

  public var title: String {
    switch self {
    case .mix: "Whole mix"
    case .pads: "Pads only"
    }
  }
}

/// Sparkle's figures (raw values match OB_ARP_*).
public enum ArpMode: Int, CaseIterable, Sendable, Codable {
  case hop = 0
  case up
  case down
  case upDown
  case leap

  public var title: String {
    switch self {
    case .hop: "Hop"
    case .up: "Up"
    case .down: "Down"
    case .upDown: "Up-down"
    case .leap: "Leap"
    }
  }
}

/// Sparkle's step length (raw values match OB_SYNTH_ARP_RATE).
public enum ArpRate: Int, CaseIterable, Sendable, Codable {
  case eighth = 0
  case sixteenth
  case eighthTriplet

  public var title: String {
    switch self {
    case .eighth: "1/8"
    case .sixteenth: "1/16"
    case .eighthTriplet: "1/8T"
    }
  }
}

/// The groove's settings as the app remembers them.
public struct GrooveSettings: Codable, Sendable, Equatable {
  public var layers: [Bool]
  public var patterns: [Int]
  public var swing: Float
  public var pump: Float
  public var chordTiming: ChordTiming

  public init(
    layers: [Bool] = [true, true, true, false, false, true],
    patterns: [Int] = [0, 0, 0, 0, 0, 0],
    swing: Float = 0.55,
    pump: Float = 8,
    chordTiming: ChordTiming = .bar
  ) {
    self.layers = layers
    self.patterns = patterns
    self.swing = swing
    self.pump = pump
    self.chordTiming = chordTiming
  }

  public init(from decoder: Decoder) throws {
    let defaults = GrooveSettings()
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let layers = try c.decodeIfPresent([Bool].self, forKey: .layers) ?? defaults.layers
    let patterns = try c.decodeIfPresent([Int].self, forKey: .patterns) ?? defaults.patterns
    self.layers = layers.count == GrooveLayer.allCases.count ? layers : defaults.layers
    self.patterns = patterns.count == GrooveLayer.allCases.count ? patterns : defaults.patterns
    swing = try c.decodeIfPresent(Float.self, forKey: .swing) ?? defaults.swing
    pump = try c.decodeIfPresent(Float.self, forKey: .pump) ?? defaults.pump
    chordTiming = try c.decodeIfPresent(ChordTiming.self, forKey: .chordTiming) ?? defaults.chordTiming
  }

  public func isOn(_ layer: GrooveLayer) -> Bool { layers[layer.rawValue] }
  public func pattern(_ layer: GrooveLayer) -> Int { patterns[layer.rawValue] }
}
