import AVFoundation
import AudioToolbox
import CoreAudio
import ObliqueCore
import ObliqueDSP
import os

/// Lock-free writes into the kernels; safe from any thread (camera queue included).
public struct ParameterSink: Sendable {
  let synth: KernelHandle
  let fx: KernelHandle
  let master: KernelHandle
  let groove: KernelHandle

  public func set(_ ref: ParamRef, _ value: Float) {
    switch ref.unit {
    case .synth: ob_synth_set_param(synth.pointer, ref.address, value)
    case .fx: ob_fx_set_param(fx.pointer, ref.address, value)
    case .master: ob_master_set_param(master.pointer, ref.address, value)
    case .groove: ob_groove_set_param(groove.pointer, ref.address, value)
    }
  }

  public func get(_ ref: ParamRef) -> Float {
    switch ref.unit {
    case .synth: ob_synth_get_param(synth.pointer, ref.address)
    case .fx: ob_fx_get_param(fx.pointer, ref.address)
    case .master: ob_master_get_param(master.pointer, ref.address)
    case .groove: ob_groove_get_param(groove.pointer, ref.address)
    }
  }

  public func info(_ ref: ParamRef) -> ObParamInfo {
    var meta = ObParamInfo()
    switch ref.unit {
    case .synth: _ = ob_synth_param_info(ref.address, &meta)
    case .fx: _ = ob_fx_param_info(ref.address, &meta)
    case .master: _ = ob_master_param_info(ref.address, &meta)
    case .groove: _ = ob_groove_param_info(ref.address, &meta)
    }
    return meta
  }
}

/// Mirrors OB_FX_METER_* in ObliqueDSP.h.
public enum FXMeter: UInt32, CaseIterable, Sendable {
  case peakL = 0
  case peakR
  case limiterGR
  case stutter
  case stutterDiv
  case freeze
  case beatPhase
  case beat
  case grains
  case safetyTrips
}

/// Mirrors OB_MASTER_METER_* in ObliqueDSP.h.
public enum MasterMeter: UInt32, CaseIterable, Sendable {
  case peakL = 0
  case peakR
  case limiterGR
  case safetyTrips
}

public struct NoteState: Sendable, Equatable {
  public var held: [UInt64] = [0, 0]
  public var latched: [UInt64] = [0, 0]
  public var sounding: [UInt64] = [0, 0]
  public var sparkle: [UInt64] = [0, 0]

  public init() {}

  public func isHeld(_ note: Int) -> Bool { Self.bit(held, note) }
  public func isLatched(_ note: Int) -> Bool { Self.bit(latched, note) }
  public func isSounding(_ note: Int) -> Bool { Self.bit(sounding, note) }
  public func isSparkle(_ note: Int) -> Bool { Self.bit(sparkle, note) }
  public var hasLatch: Bool { latched[0] != 0 || latched[1] != 0 }

  static func bit(_ words: [UInt64], _ note: Int) -> Bool {
    guard (0..<128).contains(note) else { return false }
    return words[note >> 6] & (1 << UInt64(note & 63)) != 0
  }
}

/// Where the music is, as of the last rendered cycle.
public struct TransportState: Sendable, Equatable {
  public var beat: Double = 0
  public var tempo: Float = 120
  /// Downbeat of bar 1 of the groove's current (or last) run; infinity before any.
  public var playBeat: Double = .infinity
  /// Where the groove stops; infinity while it runs on.
  public var stopBeat: Double = .infinity
  /// Scale degree of the sounding chord (0 = none).
  public var chordDegree = 0
  /// Scale degree of a chord waiting for the next bar or beat.
  public var nextDegree: Int?
  public var nextBeat: Double = 0
  public var cycles: UInt64 = 0

  public init() {}

  init(_ state: ObTransportState) {
    beat = state.beat
    tempo = state.tempo
    playBeat = state.play_beat
    stopBeat = state.stop_beat
    chordDegree = Int(state.chord_degree)
    nextDegree = state.has_next ? Int(state.next_degree) : nil
    nextBeat = state.next_beat
    cycles = state.cycles
  }

  /// The groove is playing right now.
  public var running: Bool { beat >= playBeat && beat < stopBeat }
  /// Play was asked for and the groove hasn't stopped or been told to stop.
  public var playing: Bool { playBeat.isFinite && stopBeat == .infinity }
  /// Play was asked for; the groove comes in on the next beat.
  public var starting: Bool { playing && beat < playBeat }
  /// 1-based bar of the run and beat within the bar (while running).
  public var bar: Int { Int(floor(max(0, beat - playBeat) / 4)) + 1 }
  public var beatInBar: Int { Int(floor(max(0, beat - playBeat))) % 4 + 1 }
  /// Beats until the queued chord sounds.
  public var beatsUntilNext: Double? { nextDegree == nil ? nil : max(0, nextBeat - beat) }
}

/// What the groove is playing now (changes are adopted at bar lines).
public struct GrooveState: Sendable, Equatable {
  public var layers: [Bool] = Array(repeating: false, count: GrooveLayer.allCases.count)
  public var patterns: [Int] = Array(repeating: 0, count: GrooveLayer.allCases.count)
  /// The 16th step (0...15) while running.
  public var step: Int?
  public var bar = 0

  public init() {}
}

/// One of a groove layer's patterns, for the step display.
public struct GroovePattern: Sendable, Equatable, Identifiable {
  public var id: Int { index }
  public let index: Int
  public let name: String
  /// Velocity of each of the 16 steps, 0 = rest.
  public let steps: [Int]
}

/// Plays the left hand's chords: hands each whole chord to the transport, which lines it up
/// with the groove (the next bar or beat while it runs, at once otherwise) and gives it to the
/// pad, Sparkle and the bass. Safe from any thread.
public final class ChordPlayer: @unchecked Sendable {
  private struct State: Sendable {
    var chord: Chord?
    var timing: ChordTiming = .bar
    var dropsRoot = false
  }

  private let transport: KernelHandle
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(transport: KernelHandle) {
    self.transport = transport
  }

  public func apply(_ change: ChordChange) {
    state.withLock { s in
      switch change {
      case .play(let chord): s.chord = chord
      case .stop: s.chord = nil
      }
      publish(s, timing: s.timing)
    }
  }

  public func setTiming(_ timing: ChordTiming) {
    state.withLock { $0.timing = timing }
  }

  /// While the groove's bass plays, the pad leaves the low root to it.
  public func setDropsRoot(_ drops: Bool) {
    state.withLock { s in
      guard s.dropsRoot != drops else { return }
      s.dropsRoot = drops
      var queued = ObTransportState()
      ob_transport_state(transport.pointer, &queued)
      publish(s, timing: queued.has_next ? s.timing : .free)
    }
  }

  /// Silence at once (panic).
  public func silence() {
    state.withLock { s in
      s.chord = nil
      publish(s, timing: .free)
    }
  }

  private func publish(_ s: State, timing: ChordTiming) {
    var chord = ObChord()
    if let played = s.chord {
      var notes = played.notes.map { UInt8(clamping: $0) }
      var velocities: [UInt8] = notes.indices.map { $0 == 0 ? 76 : 84 }
      if s.dropsRoot, !notes.isEmpty {
        notes.removeFirst()
        velocities.removeFirst()
      }
      let tones = played.pitchClasses.map { UInt8(clamping: $0) }
      ob_chord_set(&chord, UInt8(clamping: played.degree), notes, velocities, UInt32(notes.count), tones, UInt32(tones.count))
    }
    ob_transport_set_chord(transport.pointer, &chord, UInt32(timing.rawValue))
  }
}

/// Owns the audio graph: synth AU → instrument mixer → FX AU → master AU → main mixer → output.
/// The master runs the transport and the groove. The render thread never touches this class;
/// it only reads the C kernels and rings.
@MainActor
public final class AudioEngine {
  public let engine = AVAudioEngine()
  public let synthNode: AVAudioUnitMIDIInstrument
  public let fxNode: AVAudioUnitEffect
  public let masterNode: AVAudioUnitEffect
  public let synthUnit: SynthAudioUnit
  public let fxUnit: FXAudioUnit
  public let masterUnit: MasterAudioUnit
  public let parameters: ParameterSink
  let instrumentMixer = AVAudioMixerNode()
  let transport: KernelHandle
  let groove: KernelHandle

  /// CoreMIDI thread → synth render thread.
  let midiRing: OpaquePointer
  /// Main thread (Mac keys, Hold, panic) → synth render thread.
  let appRing: OpaquePointer
  /// CoreMIDI thread → main thread, for activity and MIDI learn.
  let monitorRing: OpaquePointer
  public let chordPlayer: ChordPlayer

  public private(set) var sampleRate: Double = 48000
  private var configurationObserver: NSObjectProtocol?
  public var onConfigurationChange: (() -> Void)?

  public init(manualRenderingFormat: AVAudioFormat? = nil) throws {
    SynthAudioUnit.register()
    FXAudioUnit.register()
    MasterAudioUnit.register()
    synthNode = AVAudioUnitMIDIInstrument(audioComponentDescription: SynthAudioUnit.componentDescription)
    fxNode = AVAudioUnitEffect(audioComponentDescription: FXAudioUnit.componentDescription)
    masterNode = AVAudioUnitEffect(audioComponentDescription: MasterAudioUnit.componentDescription)
    synthUnit = synthNode.auAudioUnit as! SynthAudioUnit
    fxUnit = fxNode.auAudioUnit as! FXAudioUnit
    masterUnit = masterNode.auAudioUnit as! MasterAudioUnit
    let transport = KernelHandle(pointer: ob_transport_create())
    let groove = KernelHandle(pointer: ob_groove_create())
    self.transport = transport
    self.groove = groove
    parameters = ParameterSink(synth: synthUnit.kernel, fx: fxUnit.kernel, master: masterUnit.kernel, groove: groove)
    synthUnit.attach(transport: transport)
    fxUnit.attach(transport: transport)
    masterUnit.attach(transport: transport, groove: groove)

    midiRing = ob_ring_create(4096)
    appRing = ob_ring_create(1024)
    monitorRing = ob_ring_create(4096)
    chordPlayer = ChordPlayer(transport: transport)
    synthUnit.attachInput(midiRing, slot: 0)
    synthUnit.attachInput(appRing, slot: 1)

    if let format = manualRenderingFormat {
      try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
      sampleRate = format.sampleRate
    } else {
      sampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
    }

    engine.attach(synthNode)
    engine.attach(instrumentMixer)
    engine.attach(fxNode)
    engine.attach(masterNode)
    connectGraph()

    if manualRenderingFormat == nil {
      configurationObserver = NotificationCenter.default.addObserver(
        forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleConfigurationChange() }
      }
    }
  }

  isolated deinit {
    if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    engine.stop()
    ob_ring_destroy(midiRing)
    ob_ring_destroy(appRing)
    ob_ring_destroy(monitorRing)
    // Nothing renders after the stop, so the kernels the units point at can go.
    ob_groove_destroy(groove.pointer)
    ob_transport_destroy(transport.pointer)
  }

  private func connectGraph() {
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
    engine.connect(synthNode, to: instrumentMixer, format: format)
    engine.connect(instrumentMixer, to: fxNode, format: format)
    engine.connect(fxNode, to: masterNode, format: format)
    engine.connect(masterNode, to: engine.mainMixerNode, format: format)
  }

  public func start() throws {
    if !engine.isInManualRenderingMode { setDeviceBufferSize(256) }
    engine.prepare()
    alignGroove()
    try engine.start()
    alignGroove()
  }

  public func stop() {
    engine.stop()
  }

  /// The groove joins the melodic bus after the FX look-ahead; delay it by the same amount.
  private func alignGroove() {
    ob_master_set_input_latency(masterUnit.kernel.pointer, ob_fx_latency_frames(fxUnit.kernel.pointer))
  }

  private func handleConfigurationChange() {
    engine.stop()
    sampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
    connectGraph()
    try? start()
    onConfigurationChange?()
  }

  private func setDeviceBufferSize(_ frames: UInt32) {
    guard let unit = engine.outputNode.audioUnit else { return }
    var size = frames
    AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &size, UInt32(MemoryLayout<UInt32>.size))
  }

  // MARK: Input from the app (main thread only: the app ring has a single producer)

  public func send(status: UInt8, _ d1: UInt8, _ d2: UInt8) {
    _ = ob_ring_push(appRing, ob_pack(OB_SOURCE_APP, UInt32(status), UInt32(d1), UInt32(d2)))
  }

  public func noteOn(_ note: Int, velocity: Int = 96) {
    send(status: 0x90, UInt8(note & 0x7F), UInt8(velocity & 0x7F))
  }

  public func noteOff(_ note: Int) {
    send(status: 0x80, UInt8(note & 0x7F), 0)
  }

  public func holdTap() {
    send(status: UInt8(OB_MSG_COMMAND), UInt8(OB_CMD_HOLD_TAP), 0)
  }

  public func panic() {
    send(status: UInt8(OB_MSG_COMMAND), UInt8(OB_CMD_PANIC), 0)
    chordPlayer.silence()
    fxUnit.panic()
  }

  public func releaseSource(_ source: UInt32) {
    send(status: UInt8(OB_MSG_COMMAND), UInt8(OB_CMD_RELEASE_SOURCE), UInt8(source & 0x1F))
  }

  // MARK: Transport

  /// Starts the groove on the next beat, or right away when nothing tempo-synced is audible.
  public func startGroove(immediate: Bool) {
    ob_transport_play(transport.pointer, immediate)
  }

  /// Stops the groove on the next beat.
  public func stopGroove() {
    ob_transport_stop(transport.pointer)
  }

  public func setTempo(_ bpm: Float) {
    ob_transport_set_tempo(transport.pointer, bpm)
  }

  public func transportState() -> TransportState {
    var state = ObTransportState()
    ob_transport_state(transport.pointer, &state)
    return TransportState(state)
  }

  public func grooveState() -> GrooveState {
    var raw = ObGrooveState()
    ob_groove_state(groove.pointer, &raw)
    var state = GrooveState()
    let patterns = withUnsafeBytes(of: raw.patterns) { Array($0) }
    for layer in GrooveLayer.allCases {
      state.layers[layer.rawValue] = raw.layers & (1 << UInt32(layer.rawValue)) != 0
      state.patterns[layer.rawValue] = Int(patterns[layer.rawValue])
    }
    state.step = raw.step >= 0 ? Int(raw.step) : nil
    state.bar = Int(raw.bar)
    return state
  }

  /// A layer's pattern table (fixed in the kernel).
  public nonisolated static func patterns(for layer: GrooveLayer) -> [GroovePattern] {
    let layerID = UInt32(layer.rawValue)
    return (0..<ob_groove_pattern_count(layerID)).map { index in
      var steps = [UInt8](repeating: 0, count: Int(OB_GROOVE_STEPS))
      _ = ob_groove_pattern_steps(layerID, index, &steps)
      return GroovePattern(index: Int(index), name: String(cString: ob_groove_pattern_name(layerID, index)), steps: steps.map(Int.init))
    }
  }

  // MARK: State for the UI

  public func noteState() -> NoteState {
    var state = NoteState()
    var held: (UInt64, UInt64) = (0, 0)
    var latched: (UInt64, UInt64) = (0, 0)
    var sounding: (UInt64, UInt64) = (0, 0)
    withUnsafeMutablePointer(to: &held) { h in
      withUnsafeMutablePointer(to: &latched) { l in
        withUnsafeMutablePointer(to: &sounding) { s in
          h.withMemoryRebound(to: UInt64.self, capacity: 2) { hp in
            l.withMemoryRebound(to: UInt64.self, capacity: 2) { lp in
              s.withMemoryRebound(to: UInt64.self, capacity: 2) { sp in
                ob_synth_note_state(synthUnit.kernel.pointer, hp, lp, sp)
              }
            }
          }
        }
      }
    }
    state.held = [held.0, held.1]
    state.latched = [latched.0, latched.1]
    state.sounding = [sounding.0, sounding.1]
    var sparkle: (UInt64, UInt64) = (0, 0)
    withUnsafeMutableBytes(of: &sparkle) { ob_synth_sparkle_state(synthUnit.kernel.pointer, $0.baseAddress!.assumingMemoryBound(to: UInt64.self)) }
    state.sparkle = [sparkle.0, sparkle.1]
    return state
  }

  public var activeVoices: Int { Int(ob_synth_active_voices(synthUnit.kernel.pointer)) }

  public func meter(_ meter: FXMeter) -> Float {
    ob_fx_meter(fxUnit.kernel.pointer, meter.rawValue)
  }

  public func meter(_ meter: MasterMeter) -> Float {
    ob_master_meter(masterUnit.kernel.pointer, meter.rawValue)
  }

  /// Drains MIDI seen by CoreMIDI since the last call (main thread only).
  public func drainMonitor() -> [UInt32] {
    var messages: [UInt32] = []
    var message: UInt32 = 0
    while ob_ring_pop(monitorRing, &message) { messages.append(message) }
    return messages
  }

  public func makeMIDIInput() -> MIDIInput {
    MIDIInput(synthRing: midiRing, monitorRing: monitorRing) { [weak self] source in
      self?.releaseSource(source)
    }
  }
}
