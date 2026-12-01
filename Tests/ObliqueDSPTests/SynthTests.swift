import Foundation
import ObliqueDSP
import Testing

/// Renders the synth against a clock the way the transport drives it: one cycle per block,
/// beats counted from integer frames, a queued chord adopted once its beat has passed.
private final class SynthHarness {
  let synth = ob_synth_create()!
  let sampleRate: Double
  let block: Int
  private var clock = ObClock()
  private var frame = 0
  private var serial: UInt32 = 0

  init(sampleRate: Double = 48000, block: Int = 512, tempo: Float = 120) {
    self.sampleRate = sampleRate
    self.block = block
    ob_synth_prepare(synth, sampleRate, UInt32(block))
    ob_clock_init(&clock, tempo, sampleRate, 0)
  }

  deinit { ob_synth_destroy(synth) }

  func set(_ id: Int, _ value: Float) { ob_synth_set_param(synth, UInt32(id), value) }
  func send(_ status: UInt32, _ d1: UInt32, _ d2: UInt32) { ob_synth_handle(synth, ob_pack(0, status, d1, d2)) }

  var beat: Double { Double(frame) * clock.beats_per_frame }

  func render(frames total: Int) -> (left: [Float], right: [Float]) {
    var left = [Float](repeating: 0, count: total)
    var right = [Float](repeating: 0, count: total)
    var offset = 0
    left.withUnsafeMutableBufferPointer { l in
      right.withUnsafeMutableBufferPointer { r in
        while offset < total {
          let n = min(block, total - offset)
          clock.beat = beat
          clock.frames = UInt32(n)
          ob_synth_render(synth, l.baseAddress! + offset, r.baseAddress! + offset, UInt32(n), &clock, 0)
          frame += n
          offset += n
          if clock.has_next && clock.next_beat <= beat + 1e-9 {
            clock.chord = clock.next
            clock.has_next = false
          }
        }
      }
    }
    return (left, right)
  }

  func render(seconds: Double) -> (left: [Float], right: [Float]) { render(frames: Int(seconds * sampleRate)) }

  /// The left hand's chord as the transport hands it over: now, or queued for `beat`.
  func chord(_ tones: [Int], notes: [Int] = [], at beat: Double? = nil) {
    var chord = ObChord()
    let n = notes.map { UInt8($0) }
    let t = tones.map { UInt8($0) }
    ob_chord_set(&chord, 1, n, nil, UInt32(n.count), t, UInt32(t.count))
    serial += 1
    chord.serial = serial
    if let beat {
      clock.next = chord
      clock.next_beat = beat
      clock.has_next = true
    } else {
      clock.chord = chord
      clock.has_next = false
    }
  }

  var held: Set<Int> {
    var held: (UInt64, UInt64) = (0, 0)
    var latched: (UInt64, UInt64) = (0, 0)
    var sounding: (UInt64, UInt64) = (0, 0)
    withUnsafeMutableBytes(of: &held) { a in
      withUnsafeMutableBytes(of: &latched) { b in
        withUnsafeMutableBytes(of: &sounding) { c in
          ob_synth_note_state(synth, a.baseAddress!.assumingMemoryBound(to: UInt64.self),
                              b.baseAddress!.assumingMemoryBound(to: UInt64.self),
                              c.baseAddress!.assumingMemoryBound(to: UInt64.self))
        }
      }
    }
    return Set((0..<128).filter { ($0 < 64 ? held.0 : held.1) & (1 << UInt64($0 & 63)) != 0 })
  }

  var sparkleNotes: Set<Int> {
    var notes: (UInt64, UInt64) = (0, 0)
    withUnsafeMutableBytes(of: &notes) { ob_synth_sparkle_state(synth, $0.baseAddress!.assumingMemoryBound(to: UInt64.self)) }
    return Set((0..<128).filter { ($0 < 64 ? notes.0 : notes.1) & (1 << UInt64($0 & 63)) != 0 })
  }

  var sparkleFired: UInt32 { ob_synth_sparkle_fired(synth) }

  func pureSine() {
    set(OB_SYNTH_OSC1_WAVE, 0)
    set(OB_SYNTH_OSC2_LEVEL, 0)
    set(OB_SYNTH_SUB_LEVEL, 0)
    set(OB_SYNTH_NOISE_LEVEL, 0)
    set(OB_SYNTH_DRIFT, 0)
    set(OB_SYNTH_LFO_PITCH, 0)
    set(OB_SYNTH_LFO_FILTER, 0)
    set(OB_SYNTH_FILTER_CUTOFF, 18000)
    set(OB_SYNTH_FILTER_ENV, 0)
    set(OB_SYNTH_AMP_ATTACK, 0.005)
  }
}

private func rms(_ x: ArraySlice<Float>) -> Float {
  guard !x.isEmpty else { return 0 }
  return sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(x.count))
}

private func goertzel(_ x: ArraySlice<Float>, frequency: Double, sampleRate: Double) -> Double {
  let k = 2 * cos(2 * Double.pi * frequency / sampleRate)
  var s1 = 0.0
  var s2 = 0.0
  for v in x {
    let s = Double(v) + k * s1 - s2
    s2 = s1
    s1 = s
  }
  return (s1 * s1 + s2 * s2 - k * s1 * s2) / Double(x.count * x.count)
}

@Suite struct SynthTests {
  @Test func parameterTableIsConsistent() {
    #expect(ob_synth_param_count() == UInt32(OB_SYNTH_PARAM_COUNT))
    var identifiers = Set<String>()
    let s = ob_synth_create()!
    defer { ob_synth_destroy(s) }
    for id in 0..<ob_synth_param_count() {
      var info = ObParamInfo()
      #expect(ob_synth_param_info(id, &info))
      identifiers.insert(String(cString: info.identifier))
      #expect(info.def >= info.min && info.def <= info.max)
      #expect(ob_synth_get_param(s, id) == info.def)
    }
    #expect(identifiers.count == Int(OB_SYNTH_PARAM_COUNT))
  }

  @Test func setParamClampsAndRoundsIntegers() {
    let h = SynthHarness()
    h.set(OB_SYNTH_AMP_SUSTAIN, 3)
    #expect(ob_synth_get_param(h.synth, UInt32(OB_SYNTH_AMP_SUSTAIN)) == 1)
    h.set(OB_SYNTH_OSC1_WAVE, 1.7)
    #expect(ob_synth_get_param(h.synth, UInt32(OB_SYNTH_OSC1_WAVE)) == 2)
  }

  @Test func noteProducesFiniteSound() {
    let h = SynthHarness()
    h.send(0x90, 60, 100)
    let out = h.render(seconds: 1)
    #expect(rms(out.left[24000...]) > 0.01)
    #expect(out.left.allSatisfy { $0.isFinite } && out.right.allSatisfy { $0.isFinite })
    #expect(ob_synth_active_voices(h.synth) == 1)
  }

  @Test func sineIsInTune() {
    let h = SynthHarness()
    h.pureSine()
    h.send(0x90, 69, 100)
    let out = h.render(seconds: 1.5)
    let tail = out.left[24000...]
    var crossings = 0
    var previous = tail.first!
    for v in tail.dropFirst() {
      if previous < 0 && v >= 0 { crossings += 1 }
      previous = v
    }
    let frequency = Double(crossings) / (Double(tail.count) / 48000)
    #expect(abs(frequency - 440) < 3)
  }

  @Test func releaseEndsInExactSilence() {
    let h = SynthHarness()
    h.set(OB_SYNTH_AMP_RELEASE, 0.1)
    h.send(0x90, 60, 100)
    _ = h.render(seconds: 0.5)
    h.send(0x80, 60, 0)
    let out = h.render(seconds: 1)
    #expect(out.left.suffix(4800).allSatisfy { $0 == 0 })
    #expect(ob_synth_active_voices(h.synth) == 0)
  }

  @Test func fmModeAddsSidebands() {
    let h = SynthHarness()
    h.pureSine()
    h.set(OB_SYNTH_FM_ON, 1)
    h.set(OB_SYNTH_FM_RATIO, 2)
    h.set(OB_SYNTH_FM_INDEX, 3)
    h.set(OB_SYNTH_FM_ENV, 0)
    h.send(0x90, 69, 100)
    let tail = h.render(seconds: 1).left[24000...]
    let carrier = goertzel(tail, frequency: 440, sampleRate: 48000)
    let sideband = goertzel(tail, frequency: 1320, sampleRate: 48000)
    let between = goertzel(tail, frequency: 1000, sampleRate: 48000)
    #expect(sideband > between * 100)
    #expect(carrier > between * 100)
  }

  @Test func voiceStealingStaysBoundedAndClickFree() {
    let h = SynthHarness()
    h.set(OB_SYNTH_AMP_ATTACK, 0.01)
    var peak: Float = 0
    var jump: Float = 0
    for note in 30..<80 {
      h.send(0x90, UInt32(note), 110)
      let out = h.render(seconds: 0.05)
      peak = max(peak, out.left.map(abs).max()!)
      for i in 1..<out.left.count { jump = max(jump, abs(out.left[i] - out.left[i - 1])) }
    }
    #expect(ob_synth_active_voices(h.synth) <= 32)
    #expect(peak < 4)
    #expect(jump < 0.5)
  }

  @Test func holdTapLatchesThroughTheSynth() {
    let h = SynthHarness()
    h.set(OB_SYNTH_AMP_RELEASE, 0.05)
    h.send(0x90, 60, 100)
    h.send(0xB0, 64, 127)
    h.send(0xB0, 64, 0)
    h.send(0x80, 60, 0)
    let out = h.render(seconds: 1)
    #expect(rms(out.left[40000...]) > 0.01)
    var held: (UInt64, UInt64) = (0, 0)
    var latched: (UInt64, UInt64) = (0, 0)
    var sounding: (UInt64, UInt64) = (0, 0)
    withUnsafeMutableBytes(of: &held) { a in
      withUnsafeMutableBytes(of: &latched) { b in
        withUnsafeMutableBytes(of: &sounding) { c in
          ob_synth_note_state(h.synth, a.baseAddress!.assumingMemoryBound(to: UInt64.self),
                              b.baseAddress!.assumingMemoryBound(to: UInt64.self),
                              c.baseAddress!.assumingMemoryBound(to: UInt64.self))
        }
      }
    }
    #expect(latched.0 & (1 << 60) != 0)
    #expect(held.0 & (1 << 60) == 0)
  }

  @Test func inputRingsAreDrainedOnRender() {
    let h = SynthHarness()
    let ring = ob_ring_create(64)!
    defer { ob_ring_destroy(ring) }
    ob_synth_attach_input(h.synth, 0, ring)
    #expect(ob_ring_push(ring, ob_pack(2, 0x90, 64, 90)))
    _ = h.render(seconds: 0.02)
    #expect(ob_synth_active_voices(h.synth) == 1)
    ob_synth_attach_input(h.synth, 0, nil)
  }

  @Test func ringRejectsWhenFull() {
    let ring = ob_ring_create(16)!
    defer { ob_ring_destroy(ring) }
    for i in 0..<16 { #expect(ob_ring_push(ring, UInt32(i))) }
    #expect(!ob_ring_push(ring, 99))
    var value: UInt32 = 0
    #expect(ob_ring_pop(ring, &value) && value == 0)
    #expect(ob_ring_push(ring, 99))
  }

  @Test func sparkleIsSilentAtDensityZero() {
    let h = SynthHarness()
    h.chord([0, 4, 7])
    _ = h.render(seconds: 2)
    #expect(h.sparkleFired == 0)
    #expect(ob_synth_active_voices(h.synth) == 0)
  }

  @Test func sparklePlaysChordTonesOnTheEighthNoteGrid() {
    let h = SynthHarness()
    h.set(OB_SYNTH_ARP_DENSITY, 1)
    h.set(OB_SYNTH_ARP_MODE, Float(OB_ARP_HOP))
    h.set(OB_SYNTH_ARP_RATE, 0)
    h.set(OB_SYNTH_ARP_RANGE, 3)
    h.chord([0, 4, 7])
    var seen = Set<Int>()
    for _ in 0..<40 {
      _ = h.render(seconds: 0.1)
      seen.formUnion(h.sparkleNotes)
    }
    #expect((16...17).contains(h.sparkleFired))
    #expect(seen.allSatisfy { [0, 4, 7].contains($0 % 12) && (48..<84).contains($0) })
    #expect(seen.contains { $0 < 60 } && seen.contains { $0 >= 72 })
  }

  @Test func sparkleDensityThinsTheSteps() {
    let h = SynthHarness()
    h.set(OB_SYNTH_ARP_DENSITY, 0.3)
    h.set(OB_SYNTH_ARP_RATE, 0)
    h.chord([2, 5, 9])
    _ = h.render(seconds: 20)
    #expect((10...40).contains(h.sparkleFired))
  }

  /// Fires one 1/16 step at a time and reads the note sounding just after it.
  private func figure(mode: Int, range: Float, steps: Int) -> [Int] {
    let h = SynthHarness()
    h.set(OB_SYNTH_ARP_DENSITY, 1)
    h.set(OB_SYNTH_ARP_MODE, Float(mode))
    h.set(OB_SYNTH_ARP_RATE, 1)
    h.set(OB_SYNTH_ARP_RANGE, range)
    h.set(OB_SYNTH_ARP_GATE, 0.05)
    h.chord([0, 4, 7])
    var notes: [Int] = []
    for _ in 0..<steps {
      _ = h.render(frames: 600)
      notes.append(h.sparkleNotes.first ?? -1)
      _ = h.render(frames: 5400)
    }
    return notes
  }

  @Test func sparkleFiguresWalkTheChordOnTheGrid() {
    #expect(figure(mode: OB_ARP_UP, range: 1, steps: 7) == [48, 52, 55, 48, 52, 55, 48])
    #expect(figure(mode: OB_ARP_DOWN, range: 1, steps: 4) == [55, 52, 48, 55])
    #expect(figure(mode: OB_ARP_UP_DOWN, range: 2, steps: 11) == [48, 52, 55, 60, 64, 67, 64, 60, 55, 52, 48])
    #expect(figure(mode: OB_ARP_LEAP, range: 2, steps: 4) == [48, 64, 55, 60])
  }

  @Test func sparkleNotesArePlucks() {
    let h = SynthHarness()
    h.pureSine()
    h.set(OB_SYNTH_AMP_ATTACK, 2)
    h.set(OB_SYNTH_ARP_DENSITY, 1)
    h.set(OB_SYNTH_ARP_RANGE, 1)
    h.set(OB_SYNTH_ARP_RATE, 0)
    h.set(OB_SYNTH_ARP_GATE, 0.4)
    h.set(OB_SYNTH_ARP_DECAY, 0.15)
    h.chord([0])
    let out = h.render(frames: 4800)
    // A 3 ms attack even though the pad's attack is 2 s, then it decays.
    #expect(rms(out.left[200..<600]) > 0.02)
    #expect(rms(out.left[4000..<4800]) < rms(out.left[200..<600]) * 0.5)
  }

  @Test func sparkleNeverCutsAPlayedNote() {
    let h = SynthHarness(tempo: 200)
    h.pureSine()
    h.set(OB_SYNTH_AMP_RELEASE, 0.05)
    h.set(OB_SYNTH_ARP_DENSITY, 1)
    h.set(OB_SYNTH_ARP_RANGE, 1)
    h.set(OB_SYNTH_ARP_RATE, 0)
    h.set(OB_SYNTH_ARP_GATE, 0.25)
    h.send(0x90, 48, 100)
    h.chord([0])
    _ = h.render(seconds: 2)
    #expect(h.sparkleFired > 5)
    h.chord([])
    _ = h.render(seconds: 1)
    #expect(ob_synth_active_voices(h.synth) == 1)
    #expect(rms(h.render(seconds: 0.2).left[...]) > 0.01)
  }

  @Test func padFollowsTheClockChordKeepingCommonTones() {
    let h = SynthHarness()
    h.set(OB_SYNTH_AMP_RELEASE, 0.05)
    h.chord([0, 4, 7], notes: [48, 55, 64])
    _ = h.render(seconds: 0.3)
    #expect(h.held == [48, 55, 64])
    #expect(ob_synth_active_voices(h.synth) == 3)
    h.chord([9, 0, 4], notes: [45, 57, 64])
    _ = h.render(seconds: 0.5)
    #expect(h.held == [45, 57, 64])
    #expect(ob_synth_active_voices(h.synth) == 3)
    h.chord([])
    _ = h.render(seconds: 0.5)
    #expect(h.held.isEmpty)
    #expect(ob_synth_active_voices(h.synth) == 0)
  }

  @Test func queuedChordChangesOnItsBeat() {
    let h = SynthHarness()
    h.set(OB_SYNTH_ARP_DENSITY, 1)
    h.set(OB_SYNTH_ARP_MODE, Float(OB_ARP_UP))
    h.set(OB_SYNTH_ARP_RANGE, 1)
    h.set(OB_SYNTH_ARP_GATE, 0.1)
    h.chord([0], notes: [48])
    h.chord([7], notes: [55], at: 2)  // 120 BPM: beat 2 = frame 48000
    var sparkle = Set<Int>()
    for _ in 0..<47 {
      _ = h.render(frames: 1000)
      sparkle.formUnion(h.sparkleNotes)
    }
    #expect(h.held == [48])
    #expect(sparkle == [48])
    _ = h.render(frames: 999)
    #expect(h.held == [48])
    _ = h.render(frames: 2)
    #expect(h.held == [55])
    sparkle = []
    for _ in 0..<20 {
      _ = h.render(frames: 1000)
      sparkle.formUnion(h.sparkleNotes)
    }
    #expect(sparkle == [55])
  }

  @Test func panicStopsSparkleAndThePadUntilTheNextChord() {
    let h = SynthHarness()
    h.set(OB_SYNTH_AMP_RELEASE, 0.05)
    h.set(OB_SYNTH_ARP_DENSITY, 1)
    h.chord([0, 7], notes: [48, 55])
    _ = h.render(seconds: 1)
    #expect(h.sparkleFired > 0)
    h.send(OB_MSG_COMMAND, UInt32(OB_CMD_PANIC), 0)
    let fired = h.sparkleFired
    _ = h.render(seconds: 2)
    #expect(h.sparkleFired == fired)
    #expect(h.sparkleNotes.isEmpty)
    #expect(h.held.isEmpty)
    #expect(ob_synth_active_voices(h.synth) == 0)
    h.chord([5], notes: [53])
    _ = h.render(seconds: 0.5)
    #expect(h.held == [53])
    #expect(h.sparkleFired > fired)
  }

  @Test func unisonWidensTheNoteAndKeepsItsLevel() {
    func render(_ unison: Float) -> [Float] {
      let h = SynthHarness()
      h.set(OB_SYNTH_OSC2_LEVEL, 0)
      h.set(OB_SYNTH_SUB_LEVEL, 0)
      h.set(OB_SYNTH_NOISE_LEVEL, 0)
      h.set(OB_SYNTH_DRIFT, 0)
      h.set(OB_SYNTH_LFO_PITCH, 0)
      h.set(OB_SYNTH_FILTER_CUTOFF, 18000)
      h.set(OB_SYNTH_FILTER_ENV, 0)
      h.set(OB_SYNTH_UNISON, unison)
      h.send(0x90, 57, 100)
      return h.render(seconds: 1.5).left
    }
    let plain = render(0)
    let wide = render(1)
    let tail = 24000..<72000
    #expect(wide.allSatisfy { $0.isFinite })
    #expect(abs(20 * log10(rms(wide[tail]) / rms(plain[tail]))) < 2)
    // The copies sit 40 cents either side of A3 (220 Hz): energy there that a single saw lacks.
    let side = 220 * pow(2, 40.0 / 1200)
    #expect(goertzel(wide[tail], frequency: side, sampleRate: 48000) > goertzel(plain[tail], frequency: side, sampleRate: 48000) * 4)
  }

  @Test func worksAtCommonSampleRates() {
    for rate in [44100.0, 48000, 96000] {
      let h = SynthHarness(sampleRate: rate, block: 256)
      h.pureSine()
      h.send(0x90, 69, 100)
      let out = h.render(seconds: 0.5)
      #expect(out.left.allSatisfy { $0.isFinite })
      #expect(rms(out.left[Int(rate * 0.25)...]) > 0.01)
    }
  }
}
