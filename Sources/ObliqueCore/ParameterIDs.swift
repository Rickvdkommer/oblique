/// Mirrors the OB_FX_* enum in ObliqueDSP.h (a test checks the two stay in sync).
public enum FXParam: UInt32, CaseIterable, Sendable, Codable {
  case filterCutoff = 0
  case filterResonance
  case filterDrive
  case stutterActive
  case stutterStartDiv
  case stutterEndDiv
  case stutterTighten
  case stutterMix
  case grainAmount
  case grainSize
  case grainDensity
  case grainSpread
  case grainPitch
  case echoTime
  case echoSync
  case echoDivision
  case echoFeedback
  case echoTone
  case echoWow
  case echoMix
  case reverbSize
  case reverbDecay
  case reverbDamping
  case reverbMod
  case reverbMix
  case reverbShimmer
  case reverbFreeze
  case outputGain
}

/// Mirrors the OB_SYNTH_* enum in ObliqueDSP.h.
public enum SynthParam: UInt32, CaseIterable, Sendable, Codable {
  case osc1Wave = 0
  case osc1Level
  case osc2Wave
  case osc2Level
  case osc2Octave
  case osc2Detune
  case pulseWidth
  case subLevel
  case noiseLevel
  case stereoSpread
  case drift
  case fmOn
  case fmRatio
  case fmIndex
  case fmEnv
  case fmDecay
  case filterCutoff
  case filterResonance
  case filterEnv
  case filterKeytrack
  case ampAttack
  case ampDecay
  case ampSustain
  case ampRelease
  case filtAttack
  case filtDecay
  case filtSustain
  case filtRelease
  case lfoRate
  case lfoPitch
  case lfoFilter
  case lfoAmp
  case velocity
  case bendRange
  case level
  case holdMode
  case holdCC
  case arpDensity
  case arpRange
  case arpGate
  case arpMode
  case arpRate
  case arpDecay
  case unison
}

/// Mirrors the OB_MASTER_* enum in ObliqueDSP.h.
public enum MasterParam: UInt32, CaseIterable, Sendable, Codable {
  case filterCutoff = 0
  case filterResonance
  case padHighpass
  case padTrim
  case outputGain
}

/// Mirrors the OB_GROOVE_* enum in ObliqueDSP.h.
public enum GrooveParam: UInt32, CaseIterable, Sendable, Codable {
  case kickOn = 0
  case clapOn
  case hatsOn
  case shakerOn
  case percOn
  case bassOn
  case kickPattern
  case clapPattern
  case hatsPattern
  case shakerPattern
  case percPattern
  case bassPattern
  case swing
  case pump
  case kickTune
  case kickDecay
  case bassCutoff
  case bassEnv
  case bassDecay
  case drumLevel
  case bassLevel

  public static func on(_ layer: GrooveLayer) -> GrooveParam { GrooveParam(rawValue: kickOn.rawValue + UInt32(layer.rawValue))! }
  public static func pattern(_ layer: GrooveLayer) -> GrooveParam { GrooveParam(rawValue: kickPattern.rawValue + UInt32(layer.rawValue))! }
}

public enum AudioUnitID: String, Sendable, Codable, CaseIterable {
  case synth, fx, master, groove
}

public struct ParamRef: Hashable, Sendable, Codable {
  public var unit: AudioUnitID
  public var address: UInt32

  public init(unit: AudioUnitID, address: UInt32) {
    self.unit = unit
    self.address = address
  }

  public static func fx(_ param: FXParam) -> ParamRef { ParamRef(unit: .fx, address: param.rawValue) }
  public static func synth(_ param: SynthParam) -> ParamRef { ParamRef(unit: .synth, address: param.rawValue) }
  public static func master(_ param: MasterParam) -> ParamRef { ParamRef(unit: .master, address: param.rawValue) }
  public static func groove(_ param: GrooveParam) -> ParamRef { ParamRef(unit: .groove, address: param.rawValue) }
}
