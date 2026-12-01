/// A sound: synth parameters plus the FX "character" settings. Hand-driven FX parameters
/// (cutoff, mixes, feedback, grains, stutter, freeze) are left to the hands.
public struct Preset: Identifiable, Sendable, Equatable {
  public enum Group: String, Sendable, CaseIterable {
    case house = "House"
    case ambient = "Ambient"
  }

  public var id: String { name }
  public let name: String
  public let blurb: String
  public let group: Group
  public let synth: [SynthParam: Float]
  public let fx: [FXParam: Float]

  public init(name: String, blurb: String, group: Group, synth: [SynthParam: Float], fx: [FXParam: Float]) {
    self.name = name
    self.blurb = blurb
    self.group = group
    self.synth = synth
    self.fx = fx
  }

  public static let house: [Preset] = [houseChords, pluck, stab, keys]
  public static let ambient: [Preset] = [airports, glass, tines, deep, choir]
  public static let all: [Preset] = house + ambient

  // MARK: House: fast attacks, short tails, no sub (the groove's bass owns the low end).

  public static let houseChords = Preset(
    name: "House Chords",
    blurb: "Warm deep-house chords",
    group: .house,
    synth: [
      .osc1Wave: 2, .osc1Level: 0.8, .osc2Wave: 3, .osc2Level: 0.5, .osc2Octave: 0, .osc2Detune: 9,
      .pulseWidth: 0.4, .subLevel: 0, .noiseLevel: 0.01, .stereoSpread: 0.6, .drift: 0.2, .fmOn: 0,
      .filterCutoff: 1500, .filterResonance: 0.2, .filterEnv: 1.6, .filterKeytrack: 0.4,
      .ampAttack: 0.012, .ampDecay: 0.9, .ampSustain: 0.55, .ampRelease: 0.45,
      .filtAttack: 0.005, .filtDecay: 0.6, .filtSustain: 0.35, .filtRelease: 0.4,
      .lfoRate: 0.2, .lfoPitch: 2, .lfoFilter: 0.15, .lfoAmp: 0, .velocity: 0.6, .level: 0,
      .arpGate: 0.25, .arpDecay: 0.3,
    ],
    fx: [.reverbSize: 0.55, .reverbDecay: 3, .reverbDamping: 0.5, .echoDivision: 3, .echoTone: 3200, .echoWow: 0.15]
  )

  public static let pluck = Preset(
    name: "Pluck",
    blurb: "Bright melodic-house pluck",
    group: .house,
    synth: [
      .osc1Wave: 2, .osc1Level: 0.85, .osc2Wave: 2, .osc2Level: 0.3, .osc2Octave: 1, .osc2Detune: 5,
      .subLevel: 0, .noiseLevel: 0, .stereoSpread: 0.5, .drift: 0.1, .fmOn: 0,
      .filterCutoff: 700, .filterResonance: 0.25, .filterEnv: 3.5, .filterKeytrack: 0.5,
      .ampAttack: 0.002, .ampDecay: 0.45, .ampSustain: 0, .ampRelease: 0.3,
      .filtAttack: 0.002, .filtDecay: 0.25, .filtSustain: 0, .filtRelease: 0.25,
      .lfoRate: 0.25, .lfoPitch: 0, .lfoFilter: 0, .lfoAmp: 0, .velocity: 0.7, .level: 1,
      .arpGate: 0.2, .arpDecay: 0.25,
    ],
    fx: [.reverbSize: 0.5, .reverbDecay: 2.5, .reverbDamping: 0.45, .echoDivision: 3, .echoTone: 3500, .echoWow: 0.1]
  )

  public static let stab = Preset(
    name: "Stab",
    blurb: "Organ chord stab",
    group: .house,
    synth: [
      .osc1Wave: 3, .osc1Level: 0.7, .osc2Wave: 3, .osc2Level: 0.45, .osc2Octave: 1, .osc2Detune: 3,
      .pulseWidth: 0.5, .subLevel: 0, .noiseLevel: 0, .stereoSpread: 0.4, .drift: 0.1, .fmOn: 0,
      .filterCutoff: 2200, .filterResonance: 0.15, .filterEnv: 1.5, .filterKeytrack: 0.3,
      .ampAttack: 0.003, .ampDecay: 0.35, .ampSustain: 0.15, .ampRelease: 0.25,
      .filtAttack: 0.002, .filtDecay: 0.18, .filtSustain: 0.2, .filtRelease: 0.2,
      .lfoRate: 0.3, .lfoPitch: 0, .lfoFilter: 0, .lfoAmp: 0, .velocity: 0.6, .level: 0,
      .arpGate: 0.2, .arpDecay: 0.2,
    ],
    fx: [.reverbSize: 0.45, .reverbDecay: 2.2, .reverbDamping: 0.55, .echoDivision: 3, .echoTone: 3000, .echoWow: 0.1]
  )

  public static let keys = Preset(
    name: "Keys",
    blurb: "Soft electric piano",
    group: .house,
    synth: [
      .fmOn: 1, .fmRatio: 1, .fmIndex: 2.2, .fmEnv: 0.85, .fmDecay: 0.6,
      .osc1Level: 0.8, .osc2Level: 0.5, .osc2Octave: 0, .osc2Detune: 3,
      .subLevel: 0, .noiseLevel: 0, .stereoSpread: 0.5, .drift: 0.1,
      .filterCutoff: 8000, .filterResonance: 0.05, .filterEnv: 0.6, .filterKeytrack: 0.3,
      .ampAttack: 0.003, .ampDecay: 1.6, .ampSustain: 0.2, .ampRelease: 0.5,
      .filtAttack: 0.005, .filtDecay: 1.2, .filtSustain: 0.4, .filtRelease: 0.5,
      .lfoRate: 4.5, .lfoPitch: 0, .lfoFilter: 0, .lfoAmp: 0.15, .velocity: 0.8, .level: 2,
      .arpGate: 0.3, .arpDecay: 0.4,
    ],
    fx: [.reverbSize: 0.5, .reverbDecay: 2.8, .reverbDamping: 0.45, .echoDivision: 3, .echoTone: 3000, .echoWow: 0.2]
  )

  // MARK: Ambient: the original slow sounds, Sparkle with long bell tails.

  public static let airports = Preset(
    name: "Airports",
    blurb: "Warm detuned pad",
    group: .ambient,
    synth: [
      .osc1Wave: 2, .osc1Level: 0.8, .osc2Wave: 2, .osc2Level: 0.6, .osc2Octave: 0, .osc2Detune: 7,
      .subLevel: 0.2, .noiseLevel: 0.02, .stereoSpread: 0.6, .drift: 0.35, .fmOn: 0,
      .filterCutoff: 2400, .filterResonance: 0.15, .filterEnv: 1.5, .filterKeytrack: 0.4,
      .ampAttack: 0.6, .ampDecay: 1.5, .ampSustain: 0.8, .ampRelease: 3.5,
      .filtAttack: 0.8, .filtDecay: 2.5, .filtSustain: 0.4, .filtRelease: 3,
      .lfoRate: 0.25, .lfoPitch: 4, .lfoFilter: 0.2, .lfoAmp: 0, .velocity: 0.5, .level: -3,
      .arpGate: 1.5, .arpDecay: 3,
    ],
    fx: [.reverbSize: 0.75, .reverbDecay: 9, .reverbDamping: 0.35, .echoDivision: 6, .echoTone: 3800, .echoWow: 0.3]
  )

  public static let glass = Preset(
    name: "Glass",
    blurb: "FM bells",
    group: .ambient,
    synth: [
      .fmOn: 1, .fmRatio: 3.5, .fmIndex: 4, .fmEnv: 0.9, .fmDecay: 2.5,
      .osc1Level: 0.8, .osc2Level: 0.7, .osc2Octave: 0, .osc2Detune: 4,
      .subLevel: 0, .noiseLevel: 0, .stereoSpread: 0.7, .drift: 0.15,
      .filterCutoff: 12000, .filterResonance: 0.05, .filterEnv: 0.5, .filterKeytrack: 0.2,
      .ampAttack: 0.002, .ampDecay: 4, .ampSustain: 0, .ampRelease: 5,
      .filtAttack: 0.01, .filtDecay: 3, .filtSustain: 0.3, .filtRelease: 4,
      .lfoRate: 0.3, .lfoPitch: 2, .lfoFilter: 0, .lfoAmp: 0, .velocity: 0.7, .level: -2,
      .arpGate: 1.5, .arpDecay: 3,
    ],
    fx: [.reverbSize: 0.85, .reverbDecay: 12, .reverbDamping: 0.25, .echoDivision: 4, .echoTone: 5000, .echoWow: 0.2]
  )

  public static let tines = Preset(
    name: "Tines",
    blurb: "FM electric piano",
    group: .ambient,
    synth: [
      .fmOn: 1, .fmRatio: 1, .fmIndex: 2.5, .fmEnv: 0.8, .fmDecay: 1,
      .osc1Level: 0.8, .osc2Level: 0.5, .osc2Octave: 0, .osc2Detune: 3,
      .subLevel: 0, .noiseLevel: 0, .stereoSpread: 0.5, .drift: 0.1,
      .filterCutoff: 9000, .filterResonance: 0.05, .filterEnv: 0.8, .filterKeytrack: 0.3,
      .ampAttack: 0.003, .ampDecay: 2.5, .ampSustain: 0.25, .ampRelease: 1.2,
      .filtAttack: 0.005, .filtDecay: 1.5, .filtSustain: 0.4, .filtRelease: 1.2,
      .lfoRate: 4, .lfoPitch: 0, .lfoFilter: 0, .lfoAmp: 0.2, .velocity: 0.8, .level: -1,
      .arpGate: 1.5, .arpDecay: 3,
    ],
    fx: [.reverbSize: 0.6, .reverbDecay: 6, .reverbDamping: 0.4, .echoDivision: 5, .echoTone: 3200, .echoWow: 0.35]
  )

  public static let deep = Preset(
    name: "Deep",
    blurb: "Slow dark drone",
    group: .ambient,
    synth: [
      .osc1Wave: 2, .osc1Level: 0.8, .osc2Wave: 3, .osc2Level: 0.6, .osc2Octave: -1, .osc2Detune: -5,
      .pulseWidth: 0.35, .subLevel: 0.5, .noiseLevel: 0.05, .stereoSpread: 0.7, .drift: 0.6, .fmOn: 0,
      .filterCutoff: 600, .filterResonance: 0.3, .filterEnv: 1, .filterKeytrack: 0.2,
      .ampAttack: 4, .ampDecay: 3, .ampSustain: 1, .ampRelease: 8,
      .filtAttack: 6, .filtDecay: 4, .filtSustain: 0.6, .filtRelease: 8,
      .lfoRate: 0.07, .lfoPitch: 3, .lfoFilter: 0.6, .lfoAmp: 0, .velocity: 0.3, .level: -3,
      .arpGate: 1.5, .arpDecay: 3,
    ],
    fx: [.reverbSize: 0.9, .reverbDecay: 20, .reverbDamping: 0.45, .echoDivision: 7, .echoTone: 2500, .echoWow: 0.4]
  )

  public static let choir = Preset(
    name: "Choir",
    blurb: "Breathy pulse pad",
    group: .ambient,
    synth: [
      .osc1Wave: 3, .osc1Level: 0.7, .osc2Wave: 3, .osc2Level: 0.7, .osc2Octave: 0, .osc2Detune: 12,
      .pulseWidth: 0.3, .subLevel: 0.1, .noiseLevel: 0.15, .stereoSpread: 0.8, .drift: 0.4, .fmOn: 0,
      .filterCutoff: 1400, .filterResonance: 0.35, .filterEnv: 0.8, .filterKeytrack: 0.5,
      .ampAttack: 1.5, .ampDecay: 2, .ampSustain: 0.9, .ampRelease: 4,
      .filtAttack: 1.2, .filtDecay: 2, .filtSustain: 0.5, .filtRelease: 4,
      .lfoRate: 5.5, .lfoPitch: 8, .lfoFilter: 0.1, .lfoAmp: 0, .velocity: 0.4, .level: -3,
      .arpGate: 1.5, .arpDecay: 3,
    ],
    fx: [.reverbSize: 0.85, .reverbDecay: 14, .reverbDamping: 0.3, .echoDivision: 6, .echoTone: 3000, .echoWow: 0.25]
  )
}
