import AVFoundation
import ObliqueAudio
import ObliqueCore
import ObliqueDSP
import Testing

@MainActor
private func render(_ audio: AudioEngine, seconds: Double) throws -> [Float] {
  let engine = audio.engine
  let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
  let end = engine.manualRenderingSampleTime + AVAudioFramePosition(seconds * engine.manualRenderingFormat.sampleRate)
  var samples: [Float] = []
  while engine.manualRenderingSampleTime < end {
    let frames = AVAudioFrameCount(min(4096, end - engine.manualRenderingSampleTime))
    _ = try engine.renderOffline(frames, to: buffer)
    samples.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
  }
  return samples
}

/// Share of energy above 1 kHz, from a plain DFT over a window of the signal.
private func brightness(_ x: [Float], sampleRate: Double) -> Double {
  let n = 4096
  let window = Array(x.suffix(n))
  var high = 0.0
  var total = 0.0
  for k in stride(from: 4, to: n / 2, by: 4) {
    var re = 0.0
    var im = 0.0
    for (i, v) in window.enumerated() {
      let phase = 2 * Double.pi * Double(k) * Double(i) / Double(n)
      re += Double(v) * cos(phase)
      im -= Double(v) * sin(phase)
    }
    let power = re * re + im * im
    total += power
    if Double(k) * sampleRate / Double(n) > 1000 { high += power }
  }
  return high / max(total, 1e-12)
}

@MainActor
private func renderRMS(_ audio: AudioEngine, seconds: Double) throws -> Float {
  let engine = audio.engine
  let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
  let end = engine.manualRenderingSampleTime + AVAudioFramePosition(seconds * engine.manualRenderingFormat.sampleRate)
  var sum: Double = 0
  var count = 0
  while engine.manualRenderingSampleTime < end {
    let frames = AVAudioFrameCount(min(4096, end - engine.manualRenderingSampleTime))
    let status = try engine.renderOffline(frames, to: buffer)
    #expect(status == .success)
    let left = buffer.floatChannelData![0]
    for i in 0..<Int(buffer.frameLength) {
      sum += Double(left[i] * left[i])
      count += 1
    }
  }
  return Float(sqrt(sum / Double(max(count, 1))))
}

@Suite @MainActor struct EngineTests {
  @Test func parameterIDsMatchTheCTables() {
    #expect(FXParam.allCases.count == Int(ob_fx_param_count()))
    for param in FXParam.allCases {
      var info = ObParamInfo()
      #expect(ob_fx_param_info(param.rawValue, &info))
      #expect(String(cString: info.identifier) == String(describing: param))
    }
    #expect(SynthParam.allCases.count == Int(ob_synth_param_count()))
    for param in SynthParam.allCases {
      var info = ObParamInfo()
      #expect(ob_synth_param_info(param.rawValue, &info))
      #expect(String(cString: info.identifier) == String(describing: param))
    }
    #expect(GrooveParam.allCases.count == Int(ob_groove_param_count()))
    for param in GrooveParam.allCases {
      var info = ObParamInfo()
      #expect(ob_groove_param_info(param.rawValue, &info))
      #expect(String(cString: info.identifier) == String(describing: param))
    }
    #expect(MasterParam.allCases.count == Int(ob_master_param_count()))
    let masterIdentifiers: [MasterParam: String] = [
      .filterCutoff: "mixCutoff", .filterResonance: "mixResonance", .padHighpass: "padHighpass", .padTrim: "padTrim", .outputGain: "outputGain",
    ]
    for param in MasterParam.allCases {
      var info = ObParamInfo()
      #expect(ob_master_param_info(param.rawValue, &info))
      #expect(String(cString: info.identifier) == masterIdentifiers[param])
    }
    #expect(GrooveLayer.allCases.count == Int(OB_GROOVE_LAYER_COUNT))
    #expect(ChordTiming.bar.rawValue == OB_TIMING_BAR && ChordTiming.beat.rawValue == OB_TIMING_BEAT)
    #expect(ArpMode.leap.rawValue == OB_ARP_LEAP)
  }

  @Test func everyLayerHasNamedPatterns() {
    for layer in GrooveLayer.allCases {
      let patterns = AudioEngine.patterns(for: layer)
      #expect(!patterns.isEmpty)
      #expect(patterns.allSatisfy { !$0.name.isEmpty && $0.steps.count == 16 })
    }
  }

  @Test func chordRendersThroughTheWholeGraph() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let audio = try AudioEngine(manualRenderingFormat: format)
    try audio.start()
    let silent = try renderRMS(audio, seconds: 0.2)
    #expect(silent == 0)
    [60, 64, 67].forEach { audio.noteOn($0) }
    let chord = try renderRMS(audio, seconds: 2)
    #expect(chord > 0.005)
    #expect(audio.activeVoices == 3)
    #expect(audio.noteState().isHeld(64))
  }

  @Test func holdAndPanicFromTheApp() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    let audio = try AudioEngine(manualRenderingFormat: format)
    try audio.start()
    audio.noteOn(60)
    audio.holdTap()
    audio.noteOff(60)
    _ = try renderRMS(audio, seconds: 0.5)
    #expect(audio.noteState().isLatched(60))
    audio.panic()
    _ = try renderRMS(audio, seconds: 0.6)
    #expect(!audio.noteState().hasLatch)
    #expect(audio.activeVoices == 0)
  }

  @Test func handCutoffDarkensTheWholeGraph() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let audio = try AudioEngine(manualRenderingFormat: format)
    audio.parameters.set(.fx(.reverbMix), 0)
    audio.parameters.set(.fx(.echoMix), 0)
    audio.parameters.set(.synth(.filterCutoff), 18000)
    audio.parameters.set(.synth(.filterEnv), 0)
    try audio.start()
    [48, 55, 64].forEach { audio.noteOn($0) }
    audio.parameters.set(.fx(.filterCutoff), 16000)
    let open = brightness(try render(audio, seconds: 1.5), sampleRate: 48000)
    audio.parameters.set(.fx(.filterCutoff), 200)
    let closed = brightness(try render(audio, seconds: 1.0), sampleRate: 48000)
    #expect(open > 0.05)
    #expect(closed < open / 20)
    #expect(audio.fxUnit.latency > 0 && audio.fxUnit.latency < 0.003)
  }

  @Test func handsChordsPlayThroughTheGraphAndNeverLatch() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let audio = try AudioEngine(manualRenderingFormat: format)
    try audio.start()
    audio.parameters.set(.synth(.ampRelease), 0.2)
    audio.parameters.set(.synth(.arpDensity), 1)
    let cmaj9 = Chord(degree: 1, roman: "I", name: "Cmaj9", notes: [36, 55, 62, 64, 71], pitchClasses: [0, 4, 7, 11, 2])
    audio.chordPlayer.apply(.play(cmaj9))
    let playing = try renderRMS(audio, seconds: 2)
    #expect(playing > 0.005)
    #expect([36, 55, 62, 64, 71].allSatisfy(audio.noteState().isHeld))
    audio.holdTap()
    _ = try renderRMS(audio, seconds: 0.1)
    #expect(!audio.noteState().hasLatch)

    let fmaj9 = Chord(degree: 4, roman: "IV", name: "Fmaj9", notes: [41, 57, 60, 64, 67], pitchClasses: [5, 9, 0, 4, 7])
    audio.chordPlayer.apply(.play(fmaj9))
    _ = try renderRMS(audio, seconds: 0.5)
    let state = audio.noteState()
    #expect(state.isHeld(41) && state.isHeld(64) && !state.isHeld(36))

    audio.parameters.set(.synth(.arpDensity), 0)
    audio.chordPlayer.apply(.stop)
    _ = try renderRMS(audio, seconds: 3)
    #expect(!(0..<128).contains(where: audio.noteState().isHeld))
    #expect(audio.noteState().sparkle == [0, 0])
  }

  @Test func theTransportFollowsWhatIsRendered() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let audio = try AudioEngine(manualRenderingFormat: format)
    audio.setTempo(120)
    try audio.start()
    _ = try render(audio, seconds: 1.1)
    var state = audio.transportState()
    #expect(abs(state.beat - 2.2) < 0.01)
    #expect(!state.running && !state.playing)
    audio.startGroove(immediate: false)
    _ = try render(audio, seconds: 0.1)
    state = audio.transportState()
    #expect(state.playBeat == 3 && state.starting)
    _ = try render(audio, seconds: 0.5)
    state = audio.transportState()
    #expect(state.running && state.bar == 1)
    audio.stopGroove()
    _ = try render(audio, seconds: 0.6)
    #expect(!audio.transportState().running)
  }

  @Test func chordsWaitForTheBarLineWhileTheGrooveRuns() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let audio = try AudioEngine(manualRenderingFormat: format)
    audio.setTempo(120)
    audio.parameters.set(.synth(.ampRelease), 0.05)
    try audio.start()
    let cmaj9 = Chord(degree: 1, roman: "I", name: "Cmaj9", notes: [36, 55, 62, 64, 71], pitchClasses: [0, 4, 7, 11, 2])
    let fmaj9 = Chord(degree: 4, roman: "IV", name: "Fmaj9", notes: [41, 57, 60, 64, 67], pitchClasses: [5, 9, 0, 4, 7])
    audio.chordPlayer.apply(.play(cmaj9))
    audio.startGroove(immediate: true)  // nothing synced is audible: bar 1 starts right away
    _ = try render(audio, seconds: 0.5)
    let playBeat = audio.transportState().playBeat
    #expect(audio.noteState().isHeld(36))
    audio.chordPlayer.apply(.play(fmaj9))  // mid-bar: waits for bar 2
    _ = try render(audio, seconds: 0.1)
    var state = audio.transportState()
    #expect(state.nextDegree == 4 && state.nextBeat == playBeat + 4)
    #expect(audio.noteState().isHeld(36) && !audio.noteState().isHeld(41))
    // Up to just before the bar line (120 BPM: a beat is 24000 frames), then across it.
    let untilBar = Int((playBeat + 4 - state.beat) * 24000)
    _ = try render(audio, seconds: Double(untilBar - 300) / 48000)
    #expect(audio.noteState().isHeld(36))
    _ = try render(audio, seconds: 600.0 / 48000)
    state = audio.transportState()
    #expect(state.chordDegree == 4 && state.nextDegree == nil)
    #expect(audio.noteState().isHeld(41) && !audio.noteState().isHeld(36))
  }

  @Test func thePadLeavesItsRootToTheBass() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let audio = try AudioEngine(manualRenderingFormat: format)
    try audio.start()
    let cmaj9 = Chord(degree: 1, roman: "I", name: "Cmaj9", notes: [36, 55, 62, 64, 71], pitchClasses: [0, 4, 7, 11, 2])
    audio.chordPlayer.apply(.play(cmaj9))
    _ = try render(audio, seconds: 0.2)
    #expect(audio.noteState().isHeld(36))
    audio.chordPlayer.setDropsRoot(true)
    _ = try render(audio, seconds: 0.2)
    #expect(!audio.noteState().isHeld(36) && audio.noteState().isHeld(55))
    audio.chordPlayer.setDropsRoot(false)
    _ = try render(audio, seconds: 0.2)
    #expect(audio.noteState().isHeld(36))
  }

  @Test func panicSilencesTheChordForGood() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let audio = try AudioEngine(manualRenderingFormat: format)
    audio.parameters.set(.synth(.ampRelease), 0.05)
    try audio.start()
    let cmaj9 = Chord(degree: 1, roman: "I", name: "Cmaj9", notes: [36, 55, 62, 64, 71], pitchClasses: [0, 4, 7, 11, 2])
    audio.chordPlayer.apply(.play(cmaj9))
    _ = try render(audio, seconds: 0.3)
    audio.panic()
    _ = try render(audio, seconds: 1)
    #expect(!(0..<128).contains(where: audio.noteState().isHeld))
    #expect(audio.activeVoices == 0)
  }

  @Test func parameterSinkWritesThroughToTheAUs() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let audio = try AudioEngine(manualRenderingFormat: format)
    audio.parameters.set(.fx(.filterCutoff), 800)
    #expect(audio.parameters.get(.fx(.filterCutoff)) == 800)
    let tree = audio.fxUnit.parameterTree!
    #expect(tree.parameter(withAddress: AUParameterAddress(FXParam.filterCutoff.rawValue))!.value == 800)
    audio.parameters.set(.synth(.ampRelease), 5)
    #expect(audio.synthUnit.parameterTree!.parameter(withAddress: AUParameterAddress(SynthParam.ampRelease.rawValue))!.value == 5)
    audio.parameters.set(.master(.filterCutoff), 900)
    #expect(audio.masterUnit.parameterTree!.parameter(withAddress: AUParameterAddress(MasterParam.filterCutoff.rawValue))!.value == 900)
    audio.parameters.set(.groove(.swing), 0.6)
    #expect(abs(audio.parameters.get(.groove(.swing)) - 0.6) < 1e-6)
  }
}
