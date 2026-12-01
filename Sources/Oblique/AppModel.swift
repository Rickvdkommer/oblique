import AppKit
import ObliqueAudio
import ObliqueCore
import ObliqueHands
import Observation
import os

let appLog = Logger(subsystem: "com.oblique.app", category: "app")

enum CameraState: Equatable {
  case off
  case requesting
  case denied
  case running(String)
  case failed(String)
}

struct OutputLevel: Equatable {
  var left: Float = 0
  var right: Float = 0
  var limiting = false
}

struct StutterState: Equatable {
  /// 0 idle, 1 waiting for the grid, 2 repeating
  var phase = 0
  var division = 2

  var divisionName: String { Format.stutterDivisions[min(max(division, 0), 4)] }
}

struct BeatState: Equatable {
  var index = 0
  var phase: Float = 0
}

/// The transport as the UI shows it, quantised to 16th notes so views redraw only when
/// something visible changes.
struct GrooveClock: Equatable {
  var playing = false
  var running = false
  var starting = false
  var stopping = false
  var bar = 0
  var beatInBar = 0
  /// The 16th step (0...15) while running.
  var step: Int?
  /// The chord that sounds and the one queued for the next bar or beat.
  var chordDegree = 0
  var nextDegree: Int?
  /// Whole beats until the queued chord sounds, and 0...1 of the wait gone.
  var beatsUntilNext = 0
  var nextProgress: Float = 0

  init() {}

  init(_ t: TransportState, timing: ChordTiming) {
    playing = t.playing
    running = t.running
    starting = t.starting
    stopping = t.running && t.stopBeat.isFinite
    if t.running {
      bar = t.bar
      beatInBar = t.beatInBar
      step = Int(floor((t.beat - t.playBeat) * 4)) % 16
    }
    chordDegree = t.chordDegree
    nextDegree = t.nextDegree
    if let remaining = t.beatsUntilNext {
      beatsUntilNext = Int(ceil(remaining))
      let span = timing == .beat ? 1.0 : 4.0
      nextProgress = Float((1 - min(remaining / span, 1)) * 16).rounded(.down) / 16
    }
  }
}

@Observable
final class AppModel {
  private(set) var audio: AudioEngine?
  private(set) var session: HandSession?
  private var midiInput: MIDIInput?
  private let recorder = Recorder()

  private(set) var midiSources: [String] = []
  private(set) var notes = NoteState()
  private(set) var voices = 0
  private(set) var midiActive = false
  private var midiActivity = Date.distantPast
  private(set) var audioError: String?

  private(set) var cameraState: CameraState = .off
  private(set) var cameraWarnings: [String] = []
  private(set) var hands: [HandSide: HandReading] = [:]
  private(set) var handStatus: [HandSide: HandStatus] = [:]
  private(set) var hud = PlayHUD()
  private(set) var rawHands: [RawHand] = []
  private(set) var aspect: Float = 16.0 / 9.0
  private(set) var fps: Double = 0

  private(set) var values: [ParamRef: Float] = [:]
  private(set) var output = OutputLevel()
  private(set) var stutter = StutterState()
  private(set) var freezeLevel: Float = 0
  private(set) var beat = BeatState()
  private(set) var clock = GrooveClock()
  /// What the groove plays now (on/off and pattern changes land on bar lines).
  private(set) var grooveLayers: [Bool] = Array(repeating: false, count: GrooveLayer.allCases.count)
  private(set) var groovePatterns: [Int] = Array(repeating: 0, count: GrooveLayer.allCases.count)
  @ObservationIgnored let patterns: [GrooveLayer: [GroovePattern]] = Dictionary(
    uniqueKeysWithValues: GrooveLayer.allCases.map { ($0, AudioEngine.patterns(for: $0)) }
  )
  @ObservationIgnored private var dropsRoot = false
  /// What to play next, from the chords played so far.
  private(set) var suggestions: [ChordSuggestion] = []
  private(set) var loop: LoopProgress?
  @ObservationIgnored private var suggester = ChordSuggester()
  @ObservationIgnored private var loggedClock = GrooveClock()
  private(set) var recordingStart: Date?
  private(set) var recordingSeconds = 0
  private(set) var lastRecording: URL?
  private(set) var noteWindowStart = 48

  var settings: AppSettings
  private(set) var learningHoldCC = false
  private(set) var cameras: [CameraDevice] = []
  var showCalibration = false
  private(set) var typingOctave = 3
  private(set) var typingVelocity = 90

  let demo: Bool

  private var refreshTimer: Timer?
  private var keyMonitor: Any?
  private var resignObserver: NSObjectProtocol?
  @ObservationIgnored private var typing = MusicalTyping()
  @ObservationIgnored private var lastLoggedChord: String?
  @ObservationIgnored private var lastLoggedMenu: RightMode = .set
  private var activity: NSObjectProtocol?

  init(demo: Bool = false) {
    self.demo = demo
    settings = demo ? AppSettings() : AppSettings.load()
    noteWindowStart = Self.typingWindow(typing.baseNote)
    if demo { loadDemoState() } else { refreshSuggestions() }
  }

  /// No MIDI device: the Mac keyboard is the instrument, and the key strip shows its letters.
  var usingComputerKeyboard: Bool { midiSources.isEmpty }

  var preset: Preset { Preset.all.first { $0.name == settings.presetName } ?? .houseChords }

  func start() {
    guard !demo, audio == nil else { return }
    do {
      let audio = try AudioEngine()
      try audio.start()
      self.audio = audio
      appLog.notice("audio running at \(audio.sampleRate) Hz")
      let midi = audio.makeMIDIInput()
      midi.onSourcesChanged = { [weak self] names in
        guard let self else { return }
        midiSources = names
        if names.isEmpty { noteWindowStart = Self.typingWindow(typing.baseNote) }
        appLog.notice("MIDI sources: \(names.joined(separator: ", "), privacy: .public)")
      }
      midiSources = midi.sourceNames
      appLog.notice("MIDI sources: \(midi.sourceNames.joined(separator: ", "), privacy: .public)")
      midiInput = midi
      audio.onConfigurationChange = { [weak self] in self?.applyPreset(self?.preset ?? .houseChords, save: false) }
      applyPreset(preset, save: false)
      applyTempo(settings.tempo)
      applyGroove()
      // The echo is a side-panel extra now: off until it's turned up.
      setEchoAmount(0)
      audio.parameters.set(.synth(.holdMode), Float(settings.holdMode))
      audio.parameters.set(.synth(.holdCC), Float(settings.holdCC))
      audio.parameters.set(.synth(.arpMode), Float(settings.play.sparkleMode.rawValue))
      audio.parameters.set(.synth(.arpRate), Float(settings.play.sparkleRate.rawValue))
      startCamera(with: audio)
    } catch {
      audioError = error.localizedDescription
      appLog.error("audio failed: \(error.localizedDescription, privacy: .public)")
    }
    activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Live performance")
    installKeyMonitor()
    refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }

  private func startCamera(with audio: AudioEngine) {
    let parameters = audio.parameters
    let player = audio.chordPlayer
    let session = HandSession(
      hands: settings.hands,
      play: settings.play,
      sink: { ref, value in parameters.set(ref, value) },
      currentValue: { ref in parameters.get(ref) },
      chords: { change in player.apply(change) }
    )
    self.session = session
    cameraState = .requesting
    Task {
      guard await CameraCapture.requestAccess() else {
        cameraState = .denied
        appLog.notice("camera access denied")
        return
      }
      do {
        try session.start(cameraID: settings.cameraID)
        cameraState = .running(session.camera.device?.localizedName ?? "Camera")
        cameraWarnings = session.camera.effectWarnings
        appLog.notice("camera running: \(session.camera.device?.localizedName ?? "?", privacy: .public)")
      } catch {
        cameraState = .failed(error.localizedDescription)
        appLog.error("camera failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  func openCameraPrivacySettings() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
  }

  private func refresh() {
    guard let audio else { return }
    let now = Date()
    let state = audio.noteState()
    if state != notes {
      notes = state
      followPlayedRange()
    }
    let count = audio.activeVoices
    if count != voices { voices = count }
    let incoming = audio.drainMonitor()
    if !incoming.isEmpty { midiActivity = now }
    let active = now.timeIntervalSince(midiActivity) < 0.15
    if active != midiActive { midiActive = active }
    if let start = recordingStart {
      let seconds = Int(now.timeIntervalSince(start))
      if seconds != recordingSeconds { recordingSeconds = seconds }
    }
    if learningHoldCC, let cc = incoming.first(where: { ($0 >> 16) & 0xF0 == 0xB0 && $0 & 0x7F >= 64 }) {
      setHoldCC(Int((cc >> 8) & 0x7F))
    }

    if let snapshot = session?.snapshot() {
      logChanges(snapshot, now: now)
      if snapshot.readings != hands { hands = snapshot.readings }
      let statuses = snapshot.readings.mapValues(\.status)
      if statuses != handStatus { handStatus = statuses }
      if snapshot.hud != hud {
        if snapshot.hud.chord != hud.chord { chordPlayed(snapshot.hud.chord) }
        hud = snapshot.hud
      }
      rawHands = snapshot.rawHands
      if snapshot.aspect != aspect { aspect = snapshot.aspect }
      if snapshot.fps != fps { fps = snapshot.fps }
    }

    var polled: [ParamRef: Float] = [:]
    for ref in ControlCatalog.watched { polled[ref] = audio.parameters.get(ref) }
    if polled != values { values = polled }

    let level = OutputLevel(left: audio.meter(MasterMeter.peakL), right: audio.meter(MasterMeter.peakR), limiting: audio.meter(MasterMeter.limiterGR) > 2)
    if level != output { output = level }
    let stutterNow = StutterState(phase: Int(audio.meter(.stutter)), division: Int(audio.meter(.stutterDiv)))
    if stutterNow != stutter { stutter = stutterNow }
    let freeze = (audio.meter(.freeze) * 20).rounded() / 20
    if freeze != freezeLevel { freezeLevel = freeze }
    let transport = audio.transportState()
    let reference = transport.running ? transport.beat - transport.playBeat : transport.beat
    let beatNow = BeatState(index: Int(floor(reference)) % 4, phase: Float((reference - floor(reference)) * 8).rounded(.down) / 8)
    if beatNow != beat { beat = beatNow }
    let clockNow = GrooveClock(transport, timing: settings.groove.chordTiming)
    if clockNow != clock { clock = clockNow }
    let grooveNow = audio.grooveState()
    if grooveNow.layers != grooveLayers { grooveLayers = grooveNow.layers }
    if grooveNow.patterns != groovePatterns { groovePatterns = grooveNow.patterns }
    // While the groove's bass plays, the pad leaves the low root to it.
    let drops = transport.playing && grooveNow.layers[GrooveLayer.bass.rawValue]
    if drops != dropsRoot {
      dropsRoot = drops
      audio.chordPlayer.setDropsRoot(drops)
    }
    logClock(clockNow)
  }

  private func logClock(_ now: GrooveClock) {
    defer { loggedClock = now }
    if now.playing != loggedClock.playing || now.running != loggedClock.running {
      appLog.notice("groove: \(now.running ? "running" : now.starting ? "starting" : "stopped", privacy: .public)\(now.stopping ? " (stopping)" : "", privacy: .public)")
    }
    if now.running, now.bar != loggedClock.bar {
      let layers = GrooveLayer.allCases.filter { grooveLayers[$0.rawValue] }.map(\.title).joined(separator: " ")
      appLog.notice("bar \(now.bar): \(layers, privacy: .public)")
    }
    if now.nextDegree != loggedClock.nextDegree, let next = now.nextDegree {
      appLog.notice("chord queued: \(next) in \(now.beatsUntilNext) beats")
    }
    if now.chordDegree != loggedClock.chordDegree {
      appLog.notice("chord sounds: \(now.chordDegree)")
    }
  }

  private func logChanges(_ snapshot: HandSnapshot, now: Date) {
    let chord = snapshot.hud.chord.map { "\($0.roman) \($0.name)" }
    if chord != lastLoggedChord {
      lastLoggedChord = chord
      appLog.notice("chord: \(chord ?? "stopped", privacy: .public)")
    }
    if snapshot.hud.rightMode != lastLoggedMenu {
      lastLoggedMenu = snapshot.hud.rightMode
      appLog.notice("right hand: \(snapshot.hud.rightMode.rawValue, privacy: .public) · effect \(snapshot.hud.effect.title, privacy: .public)")
    }
    if Int(now.timeIntervalSinceReferenceDate) % 10 == 0, Int(snapshot.time * 30) % 30 == 0 {
      let seen = snapshot.readings.values.sorted { $0.side.rawValue < $1.side.rawValue }.map { reading in
        let digits = reading.digits.map { $0 == .extended ? "|" : $0 == .curled ? "_" : "?" }.joined()
        return "\(reading.side.rawValue)=\(reading.status.rawValue) \(digits) \(reading.palmFacing.rawValue) count \(reading.fingerCount.map(String.init) ?? "-")"
      }.joined(separator: " · ")
      appLog.notice("camera \(Int(snapshot.fps)) fps, analysing \(Int(snapshot.analysisFps)) fps, \(String(format: "%.1f", snapshot.processingMs), privacy: .public) ms/frame, \(seen, privacy: .public)")
    }
  }

  /// Shifts the 25-key strip by octaves so the notes being played on a MIDI keyboard stay
  /// visible. With the Mac keyboard the strip stays on the typing octave, under its letters.
  private func followPlayedRange() {
    guard !usingComputerKeyboard else { return }
    let active = (0..<128).filter { notes.isHeld($0) || notes.isLatched($0) }
    guard let low = active.min(), let high = active.max() else { return }
    if low < noteWindowStart {
      noteWindowStart = max(0, (low / 12) * 12)
    } else if high > noteWindowStart + PianoKeys.span {
      noteWindowStart = min(127 - PianoKeys.span, ((high - PianoKeys.span + 11) / 12) * 12)
    }
  }

  /// The key strip starts an octave below the typing keys (C2 at the default octave), so the
  /// left hand's bass notes and Sparkle's high notes are on screen too.
  static func typingWindow(_ baseNote: Int) -> Int { max(0, baseNote - 12) }

  // MARK: Parameters

  func value(_ ref: ParamRef) -> Float { values[ref] ?? 0 }

  func info(_ ref: ParamRef) -> (min: Float, max: Float, log: Bool) {
    guard let audio else { return (0, 1, false) }
    let meta = audio.parameters.info(ref)
    return (meta.min, meta.max, meta.flags & 1 != 0)
  }

  func setValue(_ ref: ParamRef, _ value: Float) {
    audio?.parameters.set(ref, value)
    session?.override(ref, value: value)
    values[ref] = value
  }

  func toggle(_ ref: ParamRef) {
    setValue(ref, value(ref) > 0.5 ? 0 : 1)
  }

  /// 0...1 position of an effect along its primary macro, from the live parameter value.
  func amount(_ effect: HandEffect) -> Float {
    let primary = effect.macros(settings.play)[0]
    return primary.amount(for: value(primary.destination))
  }

  /// Sets an effect from the rack: every macro moves together, the hand picks it up from there.
  func setAmount(_ effect: HandEffect, _ amount: Float) {
    for macro in effect.macros(settings.play) {
      let (low, high) = (macro.range.lowerBound, macro.range.upperBound)
      let value = macro.curve == .exponential && low > 0 ? low * pow(high / low, amount) : low + amount * (high - low)
      setValue(macro.destination, value)
    }
  }

  // MARK: Playing

  func selectEffect(_ effect: HandEffect) {
    hud.effect = effect
    session?.select(effect)
  }

  func setKey(root: Int) {
    settings.play.key = Key(root: root, scale: settings.play.key.scale)
    session?.update(play: settings.play)
    refreshSuggestions()
    save()
  }

  func setScale(_ scale: Scale) {
    settings.play.key = Key(root: settings.play.key.root, scale: scale)
    session?.update(play: settings.play)
    suggester.reset()
    refreshSuggestions()
    save()
  }

  /// The echo, now a side-panel control: feedback and mix move together.
  static let echoMacros = [EffectMacro(.fx(.echoFeedback), 0.1...0.9), EffectMacro(.fx(.echoMix), 0...0.45)]

  var echoAmount: Float { Self.echoMacros[1].amount(for: value(.fx(.echoMix))) }

  func setEchoAmount(_ amount: Float) {
    for macro in Self.echoMacros {
      setValue(macro.destination, macro.range.lowerBound + amount * (macro.range.upperBound - macro.range.lowerBound))
    }
  }


  func stopChord() { session?.stopChord() }

  /// What the right hand's Filter sweeps; the other filter is opened so nothing stays dark
  /// out of the hand's reach.
  func setFilterTarget(_ target: FilterTarget) {
    guard target != settings.play.filterTarget else { return }
    settings.play.filterTarget = target
    audio?.parameters.set(target == .mix ? .fx(.filterCutoff) : .master(.filterCutoff), 20000)
    session?.update(play: settings.play)
    save()
  }

  func setSparkleMode(_ mode: ArpMode) {
    settings.play.sparkleMode = mode
    setValue(.synth(.arpMode), Float(mode.rawValue))
    save()
  }

  func setSparkleRate(_ rate: ArpRate) {
    settings.play.sparkleRate = rate
    setValue(.synth(.arpRate), Float(rate.rawValue))
    save()
  }

  // MARK: Groove

  /// Space: the groove comes in on the next beat (right away when nothing tempo-synced is
  /// audible) and stops on the next beat.
  func toggleTransport() {
    guard let audio else { return }
    if clock.playing {
      audio.stopGroove()
    } else {
      audio.startGroove(immediate: value(.synth(.arpDensity)) <= 0)
    }
  }

  func toggleLayer(_ layer: GrooveLayer) { setLayer(layer, on: !settings.groove.isOn(layer)) }

  func setLayer(_ layer: GrooveLayer, on: Bool) {
    settings.groove.layers[layer.rawValue] = on
    audio?.parameters.set(.groove(.on(layer)), on ? 1 : 0)
    save()
  }

  func setPattern(_ layer: GrooveLayer, _ index: Int) {
    settings.groove.patterns[layer.rawValue] = index
    audio?.parameters.set(.groove(.pattern(layer)), Float(index))
    save()
  }

  func setSwing(_ swing: Float, commit: Bool = true) {
    settings.groove.swing = swing
    setValue(.groove(.swing), swing)
    if commit { save() }
  }

  func setPump(_ pump: Float, commit: Bool = true) {
    settings.groove.pump = pump
    setValue(.groove(.pump), pump)
    if commit { save() }
  }

  func setChordTiming(_ timing: ChordTiming) {
    settings.groove.chordTiming = timing
    audio?.chordPlayer.setTiming(timing)
    save()
  }

  /// A layer is waiting for the next bar line to switch on/off or change pattern.
  func isQueued(_ layer: GrooveLayer) -> Bool {
    settings.groove.isOn(layer) != grooveLayers[layer.rawValue]
      || (settings.groove.isOn(layer) && settings.groove.pattern(layer) != groovePatterns[layer.rawValue])
  }

  private func applyGroove() {
    guard let audio else { return }
    let groove = settings.groove
    for layer in GrooveLayer.allCases {
      audio.parameters.set(.groove(.on(layer)), groove.isOn(layer) ? 1 : 0)
      audio.parameters.set(.groove(.pattern(layer)), Float(groove.pattern(layer)))
    }
    audio.parameters.set(.groove(.swing), groove.swing)
    audio.parameters.set(.groove(.pump), groove.pump)
    audio.chordPlayer.setTiming(groove.chordTiming)
  }

  /// The chord sounding now as the transport has it (differs from the hand's while a change
  /// waits for the bar line).
  var soundingChord: Chord? {
    (1...7).contains(clock.chordDegree) ? chord(degree: clock.chordDegree) : nil
  }

  func chordName(_ degree: Int) -> String {
    (1...7).contains(degree) ? chord(degree: degree).name : "silence"
  }

  private func chordPlayed(_ chord: Chord?) {
    guard let chord else { return }
    suggester.played(degree: chord.degree)
    refreshSuggestions()
  }

  private func refreshSuggestions() {
    let next = suggester.suggestions(in: settings.play.key)
    if next.suggestions != suggestions { suggestions = next.suggestions }
    if next.loop != loop { loop = next.loop }
  }

  /// The five chords the left hand plays in the current key, for the rack.
  var chordsInKey: [Chord] {
    (1...5).map { finger in
      var voicer = ChordVoicer()
      return voicer.chord(finger: finger, in: settings.play.key, voicing: settings.play.voicing)
    }
  }

  /// The chord on a scale degree (1...7) in the current key and voicing.
  func chord(degree: Int) -> Chord {
    var voicer = ChordVoicer()
    return voicer.chord(degree: degree, in: settings.play.key, voicing: settings.play.voicing)
  }

  func setVoicing(_ voicing: Voicing) {
    settings.play.voicing = voicing
    session?.update(play: settings.play)
    save()
  }


  // MARK: Sound

  func applyPreset(_ preset: Preset, save shouldSave: Bool = true) {
    settings.presetName = preset.name
    if let audio {
      let untouched: Set<SynthParam> = [.holdMode, .holdCC, .arpDensity, .arpRange, .arpMode, .arpRate]
      for param in SynthParam.allCases where !untouched.contains(param) {
        let ref = ParamRef.synth(param)
        audio.parameters.set(ref, preset.synth[param] ?? audio.parameters.info(ref).def)
      }
      for (param, value) in preset.fx { audio.parameters.set(.fx(param), value) }
    }
    if shouldSave { save() }
  }

  func applyTempo(_ tempo: Float) {
    settings.tempo = min(max(tempo, 40), 200)
    audio?.setTempo(settings.tempo)
    save()
  }

  func setHoldMode(_ mode: Int) {
    settings.holdMode = mode
    audio?.parameters.set(.synth(.holdMode), Float(mode))
    save()
  }

  func startLearningHoldCC() { learningHoldCC = true }

  func setHoldCC(_ cc: Int) {
    learningHoldCC = false
    settings.holdCC = cc
    audio?.parameters.set(.synth(.holdCC), Float(cc))
    save()
  }

  func refreshCameras() { cameras = CameraCapture.devices() }

  func selectCamera(_ camera: CameraDevice) {
    settings.cameraID = camera.id
    save()
    guard let session, case .running = cameraState else { return }
    do {
      try session.start(cameraID: camera.id)
      cameraState = .running(camera.name)
      cameraWarnings = session.camera.effectWarnings
    } catch {
      cameraState = .failed(error.localizedDescription)
    }
  }

  func holdTap() { audio?.holdTap() }

  func panic() {
    audio?.panic()
    session?.stopChord()
  }

  // MARK: Hands

  func setZoneLine(_ y: Float, commit: Bool) {
    settings.hands.zoneLine = min(max(y, 0.1), 0.7)
    session?.update(hands: settings.hands)
    if commit { save() }
  }

  func applyCalibration(_ calibration: [HandSide: HandCalibration], invertChirality: Bool) {
    settings.hands.calibration = calibration
    settings.hands.invertChirality = invertChirality
    session?.update(hands: settings.hands)
    session?.reset()
    save()
  }

  // MARK: Recording

  var isRecording: Bool { recordingStart != nil }

  func toggleRecording() {
    guard let audio else { return }
    if recorder.isRecording {
      recorder.stop()
      lastRecording = recorder.url
      recordingStart = nil
    } else {
      do {
        _ = try recorder.start(engine: audio.engine)
        recordingStart = Date()
        recordingSeconds = 0
        lastRecording = nil
      } catch {
        audioError = error.localizedDescription
      }
    }
  }

  func revealLastRecording() {
    guard let lastRecording else { return }
    NSWorkspace.shared.activateFileViewerSelecting([lastRecording])
  }

  private func save() {
    guard !demo else { return }
    try? settings.save()
  }

  // MARK: Musical typing

  /// The letter that plays `note` on the Mac keyboard at the current octave.
  func typingLabel(for note: Int) -> String? {
    let offset = note - (typingOctave + 1) * 12
    return MusicalTyping.labels.indices.contains(offset) ? MusicalTyping.labels[offset] : nil
  }

  private func installKeyMonitor() {
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
      guard let self, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
      let events: [MusicalTyping.Event]?
      if event.type == .keyUp {
        events = typing.keyUp(event.keyCode)
      } else {
        guard !showCalibration, !(NSApp.keyWindow?.firstResponder is NSTextView) else { return event }
        events = typing.keyDown(event.keyCode, isRepeat: event.isARepeat)
      }
      guard let events else { return event }
      perform(events)
      return nil
    }
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.perform(self.typing.releaseAll())
      }
    }
  }

  private func perform(_ events: [MusicalTyping.Event]) {
    for event in events {
      switch event {
      case .noteOn(let note, let velocity): audio?.noteOn(note, velocity: velocity)
      case .noteOff(let note): audio?.noteOff(note)
      case .holdTap: holdTap()
      case .freezeToggle: toggle(.fx(.reverbFreeze))
      case .transportToggle: toggleTransport()
      case .layerToggle(let layer): toggleLayer(layer)
      case .panic: panic()
      }
    }
    if typing.octave != typingOctave {
      typingOctave = typing.octave
      if usingComputerKeyboard { noteWindowStart = Self.typingWindow(typing.baseNote) }
    }
    if typing.velocity != typingVelocity { typingVelocity = typing.velocity }
  }

  // MARK: Demo state for snapshots

  private func loadDemoState() {
    let right = SyntheticHand.make(.open, side: .right, center: SIMD2(0.36, 0.58), scale: 0.17, roll: -0.1)
    let left = SyntheticHand.make(.open, side: .left, center: SIMD2(0.72, 0.5), scale: 0.16, roll: 0.15)
    let mirrored = { (hand: RawHand) in hand.joints.map { JointPoint(x: 1 - $0.x, y: $0.y, confidence: $0.confidence) } }
    let four: [DigitState] = [.curled, .extended, .extended, .extended, .extended]
    let three: [DigitState] = [.curled, .extended, .extended, .extended, .curled]
    hands = [
      .right: HandReading(side: .right, status: .inControl, features: [.openness: 0.8], digits: three, fingerCount: 3, countCandidate: 3, candidateSince: 0, palmFacing: .away, displayJoints: mirrored(right), confidence: 0.9),
      .left: HandReading(side: .left, status: .inControl, features: [.openness: 0.7], digits: four, fingerCount: 4, countCandidate: 4, candidateSince: 0, palmFacing: .toward, displayJoints: mirrored(left), confidence: 0.88),
    ]
    handStatus = [.right: .inControl, .left: .inControl]
    var voicer = ChordVoicer()
    let chord = voicer.chord(finger: 3, in: settings.play.key, voicing: settings.play.voicing)
    for degree in [1, 5, 6] { suggester.played(degree: degree) }
    refreshSuggestions()
    hud = PlayHUD(chord: chord, leftCandidate: 4, leftProgress: 0, rightMode: .menu, effect: .filter, menuCandidate: 3, menuProgress: 0.6)
    values = [
      .fx(.filterCutoff): 6200, .fx(.reverbShimmer): 0.3, .fx(.reverbMix): 0.45, .fx(.echoFeedback): 0.5,
      .fx(.echoMix): 0.25, .synth(.arpDensity): 0.4, .fx(.grainAmount): 0.1, .master(.filterCutoff): 6200,
      .groove(.swing): 0.55, .groove(.pump): 8, .synth(.arpMode): 3, .synth(.arpRate): 1,
    ]
    var transport = TransportState()
    transport.beat = 9.6
    transport.playBeat = 0
    transport.chordDegree = 6
    clock = GrooveClock(transport, timing: .bar)
    grooveLayers = [true, true, true, false, false, true]
    output = OutputLevel(left: 0.42, right: 0.38, limiting: false)
    beat = BeatState(index: 2, phase: 0.25)
    for note in chord.notes {
      notes.held[note >> 6] |= 1 << UInt64(note & 63)
      notes.sounding[note >> 6] |= 1 << UInt64(note & 63)
    }
    notes.sparkle[1] |= 1 << UInt64(76 & 63)
    noteWindowStart = 36
    midiSources = []
    cameraState = .running("FaceTime HD Camera")
    fps = 30
    voices = 6
  }
}
