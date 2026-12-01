import ObliqueCore

enum ControlCatalog {
  /// Parameters the UI polls every frame: every effect macro plus the extras in the rack.
  static let watched: [ParamRef] = {
    var refs: [ParamRef] = []
    for target in FilterTarget.allCases {
      let settings = PlaySettings(filterTarget: target)
      for effect in HandEffect.allCases {
        for macro in effect.macros(settings) where !refs.contains(macro.destination) {
          refs.append(macro.destination)
        }
      }
    }
    return refs + [
      .fx(.reverbFreeze), .fx(.stutterActive), .fx(.echoFeedback), .fx(.echoMix), .fx(.reverbDecay), .fx(.reverbSize), .fx(.echoDivision),
      .fx(.grainSize), .fx(.filterResonance), .master(.filterResonance), .master(.outputGain),
      .synth(.arpRange), .synth(.arpGate), .synth(.arpMode), .synth(.arpRate), .synth(.arpDecay),
      .groove(.swing), .groove(.pump), .groove(.kickTune), .groove(.bassCutoff),
    ]
  }()
}
