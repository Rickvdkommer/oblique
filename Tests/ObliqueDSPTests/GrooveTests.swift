import Accelerate
import Foundation
import ObliqueDSP
import Testing

// Groove kernel tests. Everything module-visible is private so the file can sit next to
// other DSP tests.

private let sampleRate = 48_000.0
private let tempo: Float = 122
private let beatsPerFrame = Double(tempo) / (60 * sampleRate)

/// Frame of `beat` for a clock that starts at beat 0 and keeps the test tempo.
private func frameOf(_ beat: Double) -> Int { Int((beat / beatsPerFrame - 1e-6).rounded(.up)) }

private func dB(_ x: Double) -> Double { x > 0 ? 20 * log10(x) : -400 }

private func chord(_ tones: [UInt8]) -> ObChord {
  var chord = ObChord()
  let notes = tones.map { 48 + $0 }
  ob_chord_set(&chord, 0, notes, nil, UInt32(notes.count), tones, UInt32(tones.count))
  return chord
}

private let cMajor = chord([0, 4, 7])
private let aMinor = chord([9, 0, 4])
private let silence = chord([])

private let layerOn = [
  OB_GROOVE_KICK_ON, OB_GROOVE_CLAP_ON, OB_GROOVE_HATS_ON, OB_GROOVE_SHAKER_ON, OB_GROOVE_PERC_ON, OB_GROOVE_BASS_ON,
]

/// One groove plus its clock and everything it rendered so far.
private final class GrooveRig {
  let groove: OpaquePointer
  var clock = ObClock()
  var left: [Float] = []
  var right: [Float] = []
  var duck: [Float] = []
  private var started = false

  init(maxFrames: Int = 4096) {
    groove = ob_groove_create()!
    ob_groove_prepare(groove, sampleRate, UInt32(maxFrames))
    ob_clock_init(&clock, tempo, sampleRate, 0)
    clock.chord = cMajor
  }

  deinit { ob_groove_destroy(groove) }

  func set(_ id: Int, _ value: Float) { ob_groove_set_param(groove, UInt32(id), value) }
  func get(_ id: Int) -> Float { ob_groove_get_param(groove, UInt32(id)) }

  /// Only the given layers on.
  func solo(_ layers: Int...) {
    for layer in 0..<layerOn.count { set(layerOn[layer], layers.contains(layer) ? 1 : 0) }
  }

  func allLayers() { for id in layerOn { set(id, 1) } }

  var state: ObGrooveState {
    var state = ObGrooveState()
    ob_groove_state(groove, &state)
    return state
  }

  var frames: Int { left.count }

  /// Renders `count` frames in blocks of `block` (0: pseudo-random sizes of 1...700 frames).
  /// `before` runs before each block (after the clock has moved on to it) with the frame the
  /// block starts at; a block never straddles a frame listed in `cuts`.
  func run(_ count: Int, block: Int = 256, cuts: [Int] = [], before: ((Int) -> Void)? = nil) {
    var l = [Float](repeating: .nan, count: 4096)
    var r = [Float](repeating: .nan, count: 4096)
    var d = [Float](repeating: .nan, count: 4096)
    var seed: UInt32 = 0x1234_5678
    var done = 0
    while done < count {
      var n = block
      if block == 0 {
        seed ^= seed << 13
        seed ^= seed >> 17
        seed ^= seed << 5
        n = 1 + Int(seed % 700)
      }
      n = min(n, count - done)
      if let cut = cuts.first(where: { $0 > frames && $0 < frames + n }) { n = cut - frames }
      if started {
        ob_clock_step(&clock, UInt32(n))
      } else {
        clock.frames = UInt32(n)
        started = true
      }
      before?(frames)
      ob_groove_render(groove, &l, &r, &d, UInt32(n), &clock)
      left.append(contentsOf: l[0..<n])
      right.append(contentsOf: r[0..<n])
      duck.append(contentsOf: d[0..<n])
      done += n
    }
  }

  /// Renders on to the frame of `beat`.
  func run(toBeat beat: Double, block: Int = 256, before: ((Int) -> Void)? = nil) {
    run(max(0, frameOf(beat) - frames), block: block, before: before)
  }
}

private func patterns(_ state: ObGrooveState) -> [Int] {
  withUnsafeBytes(of: state.patterns) { $0.map { Int($0) } }
}

private func peak(_ x: [Float], _ range: Range<Int>) -> Double {
  Double(x[range].reduce(0) { max($0, abs($1)) })
}

private func stereoPeak(_ rig: GrooveRig, _ range: Range<Int>) -> Double {
  max(peak(rig.left, range), peak(rig.right, range))
}

private func rms(_ x: [Float], _ range: Range<Int>) -> Double {
  (x[range].reduce(0.0) { $0 + Double($1) * Double($1) } / Double(range.count)).squareRoot()
}

private func stereoRMS(_ rig: GrooveRig, _ range: Range<Int>) -> Double {
  ((rms(rig.left, range) * rms(rig.left, range) + rms(rig.right, range) * rms(rig.right, range)) / 2).squareRoot()
}

/// Frames that start sound after at least `silence` frames of exact zeros (L or R).
private func onsets(_ rig: GrooveRig, _ range: Range<Int>, silence: Int = 240) -> [Int] {
  var found: [Int] = []
  var zeros = silence
  for i in range {
    if rig.left[i] != 0 || rig.right[i] != 0 {
      if zeros >= silence { found.append(i) }
      zeros = 0
    } else {
      zeros += 1
    }
  }
  return found
}

/// Fundamental (Hz) by normalised autocorrelation: the first lag within 10 % of the best,
/// refined by a parabola.
private func pitch(_ x: [Float], _ range: Range<Int>, low: Double = 30, high: Double = 250) -> Double {
  let s = Array(x[range]).map(Double.init)
  let minLag = Int(sampleRate / high)
  let maxLag = min(Int(sampleRate / low), s.count / 2)
  let n = s.count - maxLag - 1
  var r = [Double](repeating: 0, count: maxLag + 2)
  s.withUnsafeBufferPointer { p in
    let base = p.baseAddress!
    var e0 = 0.0
    vDSP_dotprD(base, 1, base, 1, &e0, vDSP_Length(n))
    for lag in max(1, minLag - 1)...(maxLag + 1) {
      var acc = 0.0
      var e1 = 0.0
      vDSP_dotprD(base, 1, base + lag, 1, &acc, vDSP_Length(n))
      vDSP_dotprD(base + lag, 1, base + lag, 1, &e1, vDSP_Length(n))
      r[lag] = acc / max(1e-30, (e0 * e1).squareRoot())
    }
  }
  let best = (minLag...maxLag).map { r[$0] }.max() ?? 0
  var lag = minLag
  while lag < maxLag && !(r[lag] >= 0.9 * best && r[lag] >= r[lag - 1] && r[lag] >= r[lag + 1]) { lag += 1 }
  let a = r[lag - 1], b = r[lag], c = r[lag + 1]
  let denom = a - 2 * b + c
  let shift = denom != 0 ? 0.5 * (a - c) / denom : 0
  return sampleRate / (Double(lag) + shift)
}

private func midi(_ hz: Double) -> Double { 69 + 12 * log2(hz / 440) }

/// Amplitude of the `hz` component in `x[range]` (Hann-windowed Goertzel).
private func tone(_ x: [Float], _ range: Range<Int>, hz: Double) -> Double {
  let n = range.count
  let w = 2 * Double.pi * hz / sampleRate
  var re = 0.0, im = 0.0, windowSum = 0.0
  for (i, j) in range.enumerated() {
    let window = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1))
    re += Double(x[j]) * window * cos(w * Double(i))
    im -= Double(x[j]) * window * sin(w * Double(i))
    windowSum += window
  }
  return 2 * (re * re + im * im).squareRoot() / windowSum
}

// ---------------------------------------------------------------------------

@Suite(.serialized) struct GrooveTests {
  @Test func parameterTable() {
    let expected = [
      "kickOn", "clapOn", "hatsOn", "shakerOn", "percOn", "bassOn", "kickPattern", "clapPattern", "hatsPattern",
      "shakerPattern", "percPattern", "bassPattern", "swing", "pump", "kickTune", "kickDecay", "bassCutoff", "bassEnv",
      "bassDecay", "drumLevel", "bassLevel",
    ]
    #expect(ob_groove_param_count() == UInt32(OB_GROOVE_PARAM_COUNT))
    #expect(expected.count == OB_GROOVE_PARAM_COUNT)
    let rig = GrooveRig()
    var names = Set<String>()
    for id in 0..<OB_GROOVE_PARAM_COUNT {
      var info = ObParamInfo()
      #expect(ob_groove_param_info(UInt32(id), &info))
      let identifier = String(cString: info.identifier)
      #expect(identifier == expected[id])
      #expect(!String(cString: info.name).isEmpty)
      names.insert(identifier)
      #expect(info.min < info.max)
      #expect(info.def >= info.min && info.def <= info.max)
      #expect(rig.get(id) == info.def)
      if id < OB_GROOVE_KICK_PATTERN {
        #expect(info.unit == UInt32(OB_UNIT_BOOL) && info.flags & UInt32(OB_PARAM_INTEGER) != 0)
        #expect(info.min == 0 && info.max == 1)
      } else if id < OB_GROOVE_SWING {
        #expect(info.unit == UInt32(OB_UNIT_INDEXED) && info.flags & UInt32(OB_PARAM_INTEGER) != 0)
        #expect(info.max == Float(ob_groove_pattern_count(UInt32(id - OB_GROOVE_KICK_PATTERN))) - 1)
        #expect(info.def == 0)
      }
    }
    #expect(names.count == OB_GROOVE_PARAM_COUNT)

    let defaults: [(Int, Float)] = [
      (OB_GROOVE_KICK_ON, 1), (OB_GROOVE_CLAP_ON, 1), (OB_GROOVE_HATS_ON, 1), (OB_GROOVE_SHAKER_ON, 0),
      (OB_GROOVE_PERC_ON, 0), (OB_GROOVE_BASS_ON, 1), (OB_GROOVE_SWING, 0.55), (OB_GROOVE_PUMP, 8),
      (OB_GROOVE_KICK_TUNE, 50), (OB_GROOVE_KICK_DECAY, 0.36), (OB_GROOVE_BASS_CUTOFF, 250), (OB_GROOVE_BASS_ENV, 2),
      (OB_GROOVE_BASS_DECAY, 0.15), (OB_GROOVE_DRUM_LEVEL, 0), (OB_GROOVE_BASS_LEVEL, 0),
    ]
    for (id, value) in defaults { #expect(rig.get(id) == value, "default of \(expected[id])") }
    var info = ObParamInfo()
    #expect(ob_groove_param_info(UInt32(OB_GROOVE_BASS_CUTOFF), &info) && info.flags & UInt32(OB_PARAM_LOG) != 0)
    #expect(ob_groove_param_info(UInt32(OB_GROOVE_BASS_DECAY), &info) && info.flags & UInt32(OB_PARAM_LOG) != 0)
    #expect(!ob_groove_param_info(UInt32(OB_GROOVE_PARAM_COUNT), &info))

    rig.set(OB_GROOVE_KICK_TUNE, 100)
    #expect(rig.get(OB_GROOVE_KICK_TUNE) == 70)
    rig.set(OB_GROOVE_KICK_TUNE, -3)
    #expect(rig.get(OB_GROOVE_KICK_TUNE) == 40)
    rig.set(OB_GROOVE_KICK_PATTERN, 1.6)
    #expect(rig.get(OB_GROOVE_KICK_PATTERN) == 2)
    rig.set(OB_GROOVE_KICK_PATTERN, 9)
    #expect(rig.get(OB_GROOVE_KICK_PATTERN) == 3)
    rig.set(OB_GROOVE_CLAP_ON, 0.4)
    #expect(rig.get(OB_GROOVE_CLAP_ON) == 0)
    rig.set(OB_GROOVE_SWING, 0.6)
    rig.set(OB_GROOVE_SWING, .nan)
    rig.set(OB_GROOVE_SWING, .infinity)
    rig.set(OB_GROOVE_SWING, -.infinity)
    #expect(rig.get(OB_GROOVE_SWING) == 0.6)
    rig.set(OB_GROOVE_PARAM_COUNT, 1)
    #expect(rig.get(OB_GROOVE_PARAM_COUNT) == 0)
  }

  @Test func patternTables() {
    let names: [[String]] = [
      ["Four", "Four + ghost", "Half", "Fill"],
      ["2 & 4", "2 & 4 + ghost", "Roll-in"],
      ["Offbeat", "Offbeat + 16ths", "16ths", "Closed offbeat"],
      ["16ths", "Offbeat"],
      ["Rim", "Tom", "Rim + tom"],
      ["Offbeat", "Rolling", "Syncopated", "Long"],
    ]
    for layer in 0..<OB_GROOVE_LAYER_COUNT {
      #expect(ob_groove_pattern_count(UInt32(layer)) == UInt32(names[layer].count))
      for (index, name) in names[layer].enumerated() {
        #expect(String(cString: ob_groove_pattern_name(UInt32(layer), UInt32(index))) == name)
      }
      #expect(ob_groove_pattern_name(UInt32(layer), UInt32(names[layer].count)) == nil)
    }
    #expect(ob_groove_pattern_count(UInt32(OB_GROOVE_LAYER_COUNT)) == 0)

    func steps(_ layer: Int, _ index: Int) -> [Int] {
      var s = [UInt8](repeating: 0xFF, count: 16)
      #expect(ob_groove_pattern_steps(UInt32(layer), UInt32(index), &s))
      return s.map(Int.init)
    }
    // 1-based "step@velocity" from the design review, as 0-based arrays.
    func hits(_ pairs: [(Int, Int)]) -> [Int] {
      var s = [Int](repeating: 0, count: 16)
      for (step, velocity) in pairs { s[step - 1] = velocity }
      return s
    }
    let k = OB_GROOVE_LAYER_KICK, c = OB_GROOVE_LAYER_CLAP, h = OB_GROOVE_LAYER_HATS
    let s = OB_GROOVE_LAYER_SHAKER, p = OB_GROOVE_LAYER_PERC, b = OB_GROOVE_LAYER_BASS
    #expect(steps(k, 0) == hits([(1, 120), (5, 120), (9, 120), (13, 120)]))
    #expect(steps(k, 1) == hits([(1, 120), (5, 120), (9, 120), (13, 120), (15, 70)]))
    #expect(steps(k, 2) == hits([(1, 120), (9, 120)]))
    #expect(steps(k, 3) == hits([(1, 120), (5, 120), (9, 120)]))
    #expect(steps(c, 0) == hits([(5, 110), (13, 110)]))
    #expect(steps(c, 1) == hits([(5, 110), (13, 110), (8, 35), (16, 45)]))
    #expect(steps(c, 2) == hits([(5, 110), (13, 110), (14, 50), (15, 70), (16, 90)]))
    #expect(steps(h, 0) == hits([(3, 100), (7, 100), (11, 100), (15, 100)]))
    #expect(
      steps(h, 1)
        == hits([
          (3, 100), (7, 100), (11, 100), (15, 100), (2, 55), (6, 55), (10, 55), (14, 55), (4, 75), (8, 75), (12, 75),
          (16, 75),
        ]))
    #expect(steps(h, 2) == Array(repeating: [40, 60, 95, 60], count: 4).flatMap { $0 })
    #expect(steps(h, 3) == hits([(3, 80), (7, 80), (11, 80), (15, 80)]))
    #expect(steps(s, 0) == Array(repeating: [50, 35, 80, 45], count: 4).flatMap { $0 })
    #expect(steps(s, 1) == hits([(3, 85), (7, 85), (11, 85), (15, 85), (4, 50), (8, 50), (12, 50), (16, 50)]))
    #expect(steps(p, 0) == hits([(4, 80), (10, 70), (14, 85)]))
    #expect(steps(p, 1) == hits([(12, 90), (14, 70), (16, 60)]))
    #expect(steps(p, 2) == hits([(4, 80), (10, 70), (14, 85), (12, 90), (16, 60)]))
    #expect(steps(b, 0) == hits([(3, 100), (7, 100), (11, 100), (15, 100)]))
    #expect(steps(b, 1) == Array(repeating: [0, 75, 110, 90], count: 4).flatMap { $0 })
    #expect(steps(b, 2) == hits([(3, 100), (6, 100), (8, 100), (11, 100), (14, 100), (16, 100)]))
    #expect(steps(b, 3) == hits([(1, 90)]))
    var scratch = [UInt8](repeating: 0, count: 16)
    #expect(!ob_groove_pattern_steps(UInt32(k), 4, &scratch))
    #expect(!ob_groove_pattern_steps(UInt32(OB_GROOVE_LAYER_COUNT), 0, &scratch))
  }

  @Test func silentBeforePlayAndAfterTails() {
    let rig = GrooveRig()
    rig.allLayers()
    rig.run(toBeat: 2)
    #expect(rig.left.allSatisfy { $0 == 0 } && rig.right.allSatisfy { $0 == 0 })
    #expect(rig.duck.allSatisfy { $0 == 1 })
    #expect(rig.state.step == -1)

    rig.clock.play_beat = 3
    rig.run(toBeat: 5)
    #expect(peak(rig.left, frameOf(2)..<frameOf(3)) == 0)
    #expect(stereoPeak(rig, frameOf(3)..<frameOf(5)) > 0.1)
    rig.clock.stop_beat = 11
    rig.run(toBeat: 14.5)
    let tail = frameOf(13.5)..<rig.frames
    #expect(stereoPeak(rig, frameOf(11)..<frameOf(11.2)) > 0, "tails ring on after the stop")
    #expect(rig.left[tail].allSatisfy { $0 == 0 } && rig.right[tail].allSatisfy { $0 == 0 })
    #expect(rig.duck[tail].allSatisfy { $0 == 1 })
    #expect(rig.state.step == -1)
    let all = 0..<rig.frames
    #expect(rig.left[all].allSatisfy { $0.isFinite } && rig.right[all].allSatisfy { $0.isFinite })
  }

  @Test func kickOnsetsOnTheBeatFromPlayBeat() {
    let rig = GrooveRig()
    rig.solo(OB_GROOVE_LAYER_KICK)
    rig.set(OB_GROOVE_KICK_DECAY, 0.15)  // each kick starts from exact silence
    // Play arrives at beat 1.4 for beat 2, which falls inside a 256-frame block.
    #expect(frameOf(2) % 256 != 0)
    rig.run(toBeat: 10.5) { _ in
      if rig.clock.beat >= 1.4 && !rig.clock.play_beat.isFinite { rig.clock.play_beat = 2 }
    }
    let found = onsets(rig, 0..<rig.frames)
    let expected = (2...10).map { frameOf(Double($0)) }
    #expect(found.count == expected.count)
    for (f, e) in zip(found, expected) { #expect(abs(f - e) <= 1, "kick onset \(f) vs grid \(e)") }
    #expect(peak(rig.left, 0..<frameOf(2)) == 0)
  }

  @Test func blockSizeIndependence() {
    let chords = [aMinor, chord([5, 9, 0, 4]), cMajor, chord([7, 11, 2])]
    let changeFrame = 4096 * 24
    let total = 4096 * 96
    func take(_ block: Int) -> GrooveRig {
      let rig = GrooveRig()
      rig.allLayers()
      rig.set(OB_GROOVE_BASS_PATTERN, 2)
      rig.set(OB_GROOVE_HATS_PATTERN, 1)
      rig.set(OB_GROOVE_PERC_PATTERN, 2)
      rig.set(OB_GROOVE_KICK_PATTERN, 1)
      rig.clock.chord = chords[0]
      rig.clock.play_beat = 1
      var next = 1
      rig.run(total, block: block, cuts: [changeFrame]) { frame in
        if !rig.clock.has_next && next < chords.count {
          rig.clock.next = chords[next]
          rig.clock.next_beat = 1 + 4 * Double(next)
          rig.clock.has_next = true
          next += 1
        }
        if frame == changeFrame {
          rig.clock.tempo = 127
          rig.clock.beats_per_frame = 127.0 / (60 * sampleRate)
        }
      }
      return rig
    }
    let a = take(64), b = take(256), c = take(4096), d = take(0)
    #expect(stereoPeak(a, 0..<total) > 0.3)
    #expect(a.clock.beat > 17, "covers four bars")
    // The contract allows 1e-6; the kernel is bit-exact.
    for other in [b, c, d] {
      #expect(a.left == other.left && a.right == other.right)
      #expect(a.duck == other.duck)
    }
  }

  @Test func swingDelaysOddSixteenthsOnly() {
    func hats(_ swing: Float) -> GrooveRig {
      let rig = GrooveRig()
      rig.solo(OB_GROOVE_LAYER_HATS)
      rig.set(OB_GROOVE_HATS_PATTERN, 2)  // closed 16ths
      rig.set(OB_GROOVE_SWING, swing)
      rig.clock.play_beat = 1
      rig.run(toBeat: 2.2)
      return rig
    }
    let straight = hats(0.5), swung = hats(0.65)
    let a = onsets(straight, 0..<straight.frames, silence: 24), b = onsets(swung, 0..<swung.frames, silence: 24)
    #expect(a.count == 5 && b.count == 5)
    guard a.count == 5 && b.count == 5 else { return }
    let delay = 0.15 * 0.5 / beatsPerFrame
    #expect(a[0] == b[0] && a[2] == b[2] && a[4] == b[4], "even 16ths stay put")
    #expect(abs(Double(b[1] - a[1]) - delay) <= 1.5, "step 2 delayed \(b[1] - a[1]) frames, expected \(delay)")
    #expect(abs(Double(b[3] - a[3]) - delay) <= 1.5)
    #expect(abs(a[1] - frameOf(1.25)) <= 1)

    func kick(_ swing: Float) -> [Float] {
      let rig = GrooveRig()
      rig.solo(OB_GROOVE_LAYER_KICK)
      rig.set(OB_GROOVE_KICK_PATTERN, 1)  // every kick pattern sits on even 16ths
      rig.set(OB_GROOVE_SWING, swing)
      rig.clock.play_beat = 0
      rig.run(toBeat: 4)
      return rig.left
    }
    #expect(kick(0.5) == kick(0.75), "the kick stays straight")

    func clap(_ swing: Float) -> [Float] {
      let rig = GrooveRig()
      rig.solo(OB_GROOVE_LAYER_CLAP)
      rig.set(OB_GROOVE_CLAP_PATTERN, 1)  // ghosts on odd 16ths
      rig.set(OB_GROOVE_SWING, swing)
      rig.clock.play_beat = 0
      rig.run(toBeat: 4)
      return rig.left
    }
    #expect(clap(0.5) == clap(0.75), "the clap stays straight")

    // The bass swings half as far: Syncopated plays 1-based steps 3 (straight), 6 and 8 (odd 16ths).
    func bass(_ swing: Float) -> [Int] {
      let rig = GrooveRig()
      rig.solo(OB_GROOVE_LAYER_BASS)
      rig.set(OB_GROOVE_BASS_PATTERN, 2)
      rig.set(OB_GROOVE_SWING, swing)
      rig.clock.play_beat = 0
      rig.run(toBeat: 2.2)
      return onsets(rig, 0..<rig.frames)
    }
    let even = bass(0.5), odd = bass(0.65)
    #expect(even.count == 3 && odd.count == 3)
    if even.count == 3 && odd.count == 3 {
      #expect(even[0] == odd[0])
      for i in 1...2 {
        let shift = Double(odd[i] - even[i])
        #expect(abs(shift - 0.15 * 0.25 / beatsPerFrame) <= 1.5, "bass note \(i) moved \(shift) frames")
      }
    }
  }

  @Test func closedHatChokesTheOpenHat() {
    func take(_ pattern: Float) -> GrooveRig {
      let rig = GrooveRig()
      rig.solo(OB_GROOVE_LAYER_HATS)
      rig.set(OB_GROOVE_HATS_PATTERN, pattern)
      rig.set(OB_GROOVE_SWING, 0.5)
      rig.clock.play_beat = 1
      rig.run(toBeat: 2.4)
      return rig
    }
    let open = take(0), both = take(1)  // Offbeat; Offbeat + 16ths
    // Open hat on beat 1.5, closed hat on 1.75; the next hit is on 2.25.
    let closed = frameOf(1.75)
    let gap = (closed + 4800)..<(frameOf(2.25) - 10)
    #expect(open.left[gap].contains { $0 != 0 }, "the open hat rings on by itself")
    #expect(both.left[gap].allSatisfy { $0 == 0 }, "choked")
    #expect(stereoPeak(both, closed..<(closed + 48)) > 0.01)
  }

  @Test func layerAndPatternChangesWaitForTheBarLine() {
    let rig = GrooveRig()
    rig.solo(OB_GROOVE_LAYER_KICK)
    rig.set(OB_GROOVE_KICK_DECAY, 0.15)
    rig.clock.play_beat = 0
    rig.run(toBeat: 2.3)
    rig.set(OB_GROOVE_KICK_ON, 0)
    rig.run(toBeat: 3.6)
    #expect(rig.state.layers & 1 == 1, "still playing until the bar line")
    #expect(rig.state.step == 14 && rig.state.bar == 0)
    rig.run(toBeat: 8.2)
    #expect(rig.state.layers & 1 == 0)
    #expect(rig.state.bar == 2)
    let kicks = onsets(rig, 0..<rig.frames)
    #expect(kicks.count == 4)
    for (f, beat) in zip(kicks, [0.0, 1, 2, 3]) { #expect(abs(f - frameOf(beat)) <= 1) }

    let swap = GrooveRig()
    swap.solo(OB_GROOVE_LAYER_KICK)
    swap.set(OB_GROOVE_KICK_DECAY, 0.15)
    swap.clock.play_beat = 0
    swap.run(toBeat: 1.5)
    swap.set(OB_GROOVE_KICK_PATTERN, 2)  // Half
    swap.run(toBeat: 3.9)
    #expect(patterns(swap.state)[0] == 0)
    swap.run(toBeat: 8.5)
    #expect(patterns(swap.state)[0] == 2)
    let found = onsets(swap, 0..<swap.frames)
    let expected = [0.0, 1, 2, 3, 4, 6, 8].map(frameOf)
    #expect(found.count == expected.count)
    for (f, e) in zip(found, expected) { #expect(abs(f - e) <= 1) }

    // Stopped: adopted at once.
    let idle = GrooveRig()
    idle.run(256)
    idle.set(OB_GROOVE_KICK_PATTERN, 3)
    idle.set(OB_GROOVE_SHAKER_ON, 1)
    idle.set(OB_GROOVE_CLAP_ON, 0)
    idle.run(256)
    #expect(patterns(idle.state)[0] == 3)
    #expect(idle.state.layers == 0b101101)
    #expect(idle.state.step == -1)
  }

  @Test func stopStartsNoStepsAndTailsRingOut() {
    // Stopping at beat 9 must sound exactly like switching every layer off at that bar line.
    func take(stop: Bool) -> GrooveRig {
      let rig = GrooveRig()
      rig.allLayers()
      rig.set(OB_GROOVE_BASS_PATTERN, 3)  // a held note running into the stop
      rig.clock.chord = aMinor
      rig.clock.play_beat = 1
      if stop { rig.clock.stop_beat = 9 }
      rig.run(toBeat: 14) { _ in
        if !stop && rig.clock.beat >= 7 { for id in layerOn { rig.set(id, 0) } }
      }
      return rig
    }
    let stopped = take(stop: true), muted = take(stop: false)
    #expect(stopped.left == muted.left && stopped.right == muted.right)
    #expect(stereoPeak(stopped, frameOf(9)..<frameOf(9.1)) > 1e-3, "tails ring on")
    #expect(stopped.state.step == -1 && stopped.state.bar == 0)
    let quiet = frameOf(13)..<stopped.frames
    #expect(stopped.left[quiet].allSatisfy { $0 == 0 })
    #expect(stopped.duck[quiet].allSatisfy { $0 == 1 })

    // Nothing starts at or after stop_beat: the kick due on beat 9 is not there.
    let kick = GrooveRig()
    kick.solo(OB_GROOVE_LAYER_KICK)
    kick.set(OB_GROOVE_KICK_DECAY, 0.15)
    kick.clock.play_beat = 1
    kick.clock.stop_beat = 9
    kick.run(toBeat: 12)
    let found = onsets(kick, 0..<kick.frames)
    #expect(found.count == 8)
    #expect(found.last.map { abs($0 - frameOf(8)) <= 1 } == true)
  }

  @Test func bassFollowsTheChordRoot() {
    func bass(_ chord: ObChord) -> Double {
      let rig = GrooveRig()
      rig.solo(OB_GROOVE_LAYER_BASS)
      rig.set(OB_GROOVE_BASS_PATTERN, 3)  // Long
      rig.clock.chord = chord
      rig.clock.play_beat = 0
      rig.run(toBeat: 2)
      return midi(pitch(rig.left, frameOf(1)..<frameOf(1.6)))
    }
    #expect(abs(bass(cMajor) - 36) < 0.2, "C -> C2")
    #expect(abs(bass(aMinor) - 33) < 0.2, "A -> A1")
    #expect(abs(bass(chord([4, 7, 11])) - 28) < 0.2, "E -> E1")
    #expect(abs(bass(chord([3, 7, 10])) - 39) < 0.2, "D# -> D#2")
  }

  @Test func chordChangeAtTheBarLineMovesTheBass() {
    func take(change: Bool) -> GrooveRig {
      let rig = GrooveRig()
      rig.solo(OB_GROOVE_LAYER_BASS)
      rig.set(OB_GROOVE_BASS_PATTERN, 3)
      rig.clock.chord = cMajor
      rig.clock.play_beat = 0
      if change {
        rig.clock.next = aMinor
        rig.clock.next_beat = 4
        rig.clock.has_next = true
      }
      rig.run(toBeat: 6)
      return rig
    }
    let moved = take(change: true), held = take(change: false)
    let first = moved.left.indices.first { moved.left[$0] != held.left[$0] }
    #expect(first != nil)
    // The 40 ms glide starts on the bar line (float phase hides its first fraction of a millisecond).
    if let first { #expect(first >= frameOf(4) && first <= frameOf(4) + 96, "changes at \(first), bar line \(frameOf(4))") }
    #expect(abs(midi(pitch(moved.left, frameOf(4.3)..<frameOf(5))) - 33) < 0.2)
    #expect(abs(midi(pitch(held.left, frameOf(4.3)..<frameOf(5))) - 36) < 0.2)
    #expect(stereoPeak(moved, frameOf(4)..<frameOf(4.1)) > 0.05, "glides, no gap")

    // A silent chord releases the bass.
    let rest = GrooveRig()
    rest.solo(OB_GROOVE_LAYER_BASS)
    rest.set(OB_GROOVE_BASS_PATTERN, 3)
    rest.clock.play_beat = 0
    rest.clock.next = silence
    rest.clock.next_beat = 4
    rest.clock.has_next = true
    rest.run(toBeat: 8)
    #expect(stereoPeak(rest, frameOf(3)..<frameOf(4)) > 0.05)
    #expect(rest.left[(frameOf(4) + 4800)..<rest.frames].allSatisfy { $0 == 0 })
  }

  @Test func syncopatedAnticipatesTheNextRootAndFifthComesFromTheChord() {
    // Bm7b5: the fifth is F (a diminished fifth), not F#.
    let rig = GrooveRig()
    rig.solo(OB_GROOVE_LAYER_BASS)
    rig.set(OB_GROOVE_BASS_PATTERN, 2)
    rig.set(OB_GROOVE_SWING, 0.5)
    rig.clock.chord = chord([11, 2, 5, 9])
    rig.clock.play_beat = 0
    rig.clock.next = cMajor
    rig.clock.next_beat = 4
    rig.clock.has_next = true
    rig.run(toBeat: 5)
    #expect(abs(midi(pitch(rig.left, frameOf(0.55)..<frameOf(0.95))) - 35) < 0.2, "root B1")
    #expect(abs(midi(pitch(rig.left, frameOf(3.27)..<frameOf(3.47), low: 60)) - 41) < 0.2, "fifth F2")
    #expect(abs(midi(pitch(rig.left, frameOf(3.77)..<frameOf(3.98))) - 36) < 0.2, "step 16 plays the next root")
  }

  @Test func bassDucksUnderTheKick() {
    func take(bass: Bool) -> GrooveRig {
      let rig = GrooveRig()
      if bass { rig.solo(OB_GROOVE_LAYER_KICK, OB_GROOVE_LAYER_BASS) } else { rig.solo(OB_GROOVE_LAYER_KICK) }
      rig.set(OB_GROOVE_BASS_PATTERN, 3)
      rig.clock.play_beat = 0
      rig.run(toBeat: 8)
      return rig
    }
    let mix = take(bass: true), kick = take(bass: false)
    let bass = zip(mix.left, kick.left).map { $0.0 - $0.1 }
    let ms = Int(sampleRate / 1000)
    let c2 = 440 * pow(2, (36 - 69) / 12.0)
    for beat in [5.0, 6, 7] {
      let k = frameOf(beat)
      let under = (k + 5 * ms)..<(k + 55 * ms), before = (k - 60 * ms)..<(k - 10 * ms)
      // Sub -18 dB, saw -6 dB: at most -13 dB at the fundamental (the saw has one too), a little
      // less through the drive.
      let sub = dB(tone(bass, under, hz: c2)) - dB(tone(bass, before, hz: c2))
      let all = dB(rms(bass, under)) - dB(rms(bass, before))
      #expect(sub < -9.5, "beat \(beat): fundamental \(sub) dB under the kick")
      #expect(all < -6, "beat \(beat): bass \(all) dB under the kick")
    }
  }

  @Test func pumpDucksTheMelodicBus() {
    let rig = GrooveRig()
    rig.clock.play_beat = 0
    rig.run(toBeat: 9)
    func depth(_ beat: Double) -> Double { dB(Double(rig.duck[frameOf(beat)..<frameOf(beat + 0.1)].min()!)) }
    #expect(abs(depth(0)) < 0.3, "fades in from nothing")
    #expect(abs(depth(1) + 2) < 0.15)
    #expect(abs(depth(2) + 4) < 0.15)
    #expect(abs(depth(3) + 6) < 0.15)
    for beat in [4.0, 5, 6, 7, 8] {
      #expect(abs(depth(beat) + 8) < 0.05, "beat \(beat): \(depth(beat)) dB")
      #expect(dB(Double(rig.duck[frameOf(beat + 0.65)])) > -1)
      #expect(rig.duck[frameOf(beat + 0.7)..<frameOf(beat + 1) - 60].allSatisfy { $0 == 1 })
    }
    // The ramp starts a millisecond ahead of the kick.
    let k = frameOf(5)
    #expect(rig.duck[k - 60] == 1 && rig.duck[k - 24] < 1 && rig.duck[k - 24] > 0.75)
    #expect(rig.duck.allSatisfy { $0 > 0 && $0 <= 1 })

    let off = GrooveRig()
    off.solo(OB_GROOVE_LAYER_CLAP, OB_GROOVE_LAYER_HATS, OB_GROOVE_LAYER_BASS)
    off.clock.play_beat = 0
    off.run(toBeat: 6)
    #expect(off.duck.allSatisfy { $0 == 1 })

    let flat = GrooveRig()
    flat.set(OB_GROOVE_PUMP, 0)
    flat.clock.play_beat = 0
    flat.run(toBeat: 6)
    #expect(flat.duck.allSatisfy { $0 == 1 })
  }

  @Test func levelsAtDefaults() {
    func alone(_ layer: Int) -> GrooveRig {
      let rig = GrooveRig()
      rig.solo(layer)
      rig.clock.chord = aMinor
      rig.clock.play_beat = 1
      rig.run(toBeat: 5)
      return rig
    }
    let bar = frameOf(1)..<frameOf(5)
    let kick = alone(OB_GROOVE_LAYER_KICK)
    let kickPeak = dB(stereoPeak(kick, bar))
    #expect(abs(kickPeak + 6) <= 1.5, "kick peak \(kickPeak) dBFS")
    let targets: [(Int, Double, String)] = [
      (OB_GROOVE_LAYER_CLAP, -7, "clap"), (OB_GROOVE_LAYER_HATS, -13, "open hats"),
      (OB_GROOVE_LAYER_SHAKER, -20, "shaker"), (OB_GROOVE_LAYER_PERC, -13, "rim"),
    ]
    for (layer, target, name) in targets {
      let level = dB(stereoPeak(alone(layer), bar)) - kickPeak
      #expect(abs(level - target) <= 2.5, "\(name) peak \(level) dB vs the kick, want \(target)")
    }
    let bass = alone(OB_GROOVE_LAYER_BASS)
    let under = dB(stereoRMS(kick, bar)) - dB(stereoRMS(bass, bar))
    #expect(under >= 3 && under <= 6, "bass RMS \(under) dB under the kick")
    #expect(stereoPeak(bass, bar) > 0.05)
    #expect(bass.left == bass.right && kick.left == kick.right, "kick and bass are centred")

    let full = GrooveRig()
    full.allLayers()
    full.clock.chord = aMinor
    full.clock.play_beat = 1
    full.run(toBeat: 9)
    let all = 0..<full.frames
    #expect(full.left.allSatisfy { $0.isFinite } && full.right.allSatisfy { $0.isFinite })
    #expect(dB(stereoPeak(full, all)) < -1)
    for start in [1.0, 5] {
      let bar = frameOf(start)..<frameOf(start + 4)
      for channel in [full.left, full.right] {
        let dc = channel[bar].reduce(0.0) { $0 + Double($1) } / Double(bar.count)
        #expect(abs(dc) < 1e-3, "DC \(dc) over the bar from beat \(start)")
      }
      #expect(stereoRMS(full, bar) > 0.05)
    }
  }

  @Test func resetThenContinue() {
    let rig = GrooveRig()
    rig.allLayers()
    rig.set(OB_GROOVE_BASS_PATTERN, 3)
    rig.clock.play_beat = 0
    rig.run(toBeat: 6.3)
    ob_groove_reset(rig.groove)
    let after = rig.frames
    rig.run(toBeat: 12.1)
    let rest = after..<rig.frames
    #expect(rig.left[rest].allSatisfy { $0.isFinite && abs($0) < 1 })
    #expect(rig.duck[rest].allSatisfy { $0 > 0 && $0 <= 1 })
    #expect(stereoPeak(rig, frameOf(7)..<frameOf(7.05)) > 0.2, "the next kick plays")
    #expect(stereoPeak(rig, frameOf(9)..<frameOf(10)) > 0.2)
    #expect(rig.state.step == 0 && rig.state.bar == 3)
    #expect(patterns(rig.state)[5] == 3 && rig.state.layers == 0b111111)

    // Reset while stopped: silence stays silence.
    let idle = GrooveRig()
    idle.run(1024)
    ob_groove_reset(idle.groove)
    idle.run(1024)
    #expect(idle.left.allSatisfy { $0 == 0 } && idle.duck.allSatisfy { $0 == 1 })
  }
}
