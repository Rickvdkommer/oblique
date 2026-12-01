import Foundation
import ObliqueDSP
import Testing

private struct SpecRow {
  let id: Int
  let identifier: String
  let name: String
  let min: Float
  let max: Float
  let def: Float
  let unit: Int
  let flags: Int
}

private let kLog = OB_PARAM_LOG
private let kInt = OB_PARAM_INTEGER

private let spec: [SpecRow] = [
  SpecRow(id: OB_FX_FILTER_CUTOFF, identifier: "filterCutoff", name: "Filter Cutoff", min: 40, max: 20000, def: 20000, unit: OB_UNIT_HZ, flags: kLog),
  SpecRow(id: OB_FX_FILTER_RESONANCE, identifier: "filterResonance", name: "Resonance", min: 0, max: 1, def: 0.2, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_FILTER_DRIVE, identifier: "filterDrive", name: "Drive", min: 0, max: 1, def: 0.1, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_STUTTER_ACTIVE, identifier: "stutterActive", name: "Stutter", min: 0, max: 1, def: 0, unit: OB_UNIT_BOOL, flags: kInt),
  SpecRow(id: OB_FX_STUTTER_START_DIV, identifier: "stutterStartDiv", name: "Stutter Start", min: 0, max: 4, def: 2, unit: OB_UNIT_INDEXED, flags: kInt),
  SpecRow(id: OB_FX_STUTTER_END_DIV, identifier: "stutterEndDiv", name: "Stutter End", min: 0, max: 4, def: 4, unit: OB_UNIT_INDEXED, flags: kInt),
  SpecRow(id: OB_FX_STUTTER_TIGHTEN, identifier: "stutterTighten", name: "Tighten", min: 0, max: 1, def: 1, unit: OB_UNIT_BOOL, flags: kInt),
  SpecRow(id: OB_FX_STUTTER_MIX, identifier: "stutterMix", name: "Stutter Mix", min: 0, max: 1, def: 1, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_GRAIN_AMOUNT, identifier: "grainAmount", name: "Grains", min: 0, max: 1, def: 0, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_GRAIN_SIZE, identifier: "grainSize", name: "Grain Size", min: 40, max: 400, def: 160, unit: OB_UNIT_MS, flags: 0),
  SpecRow(id: OB_FX_GRAIN_DENSITY, identifier: "grainDensity", name: "Density", min: 2, max: 40, def: 14, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_GRAIN_SPREAD, identifier: "grainSpread", name: "Spread", min: 0, max: 2, def: 0.8, unit: OB_UNIT_SECONDS, flags: 0),
  SpecRow(id: OB_FX_GRAIN_PITCH, identifier: "grainPitch", name: "Octave Jumps", min: 0, max: 1, def: 0.35, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_ECHO_TIME, identifier: "echoTime", name: "Echo Time", min: 20, max: 2000, def: 500, unit: OB_UNIT_MS, flags: kLog),
  SpecRow(id: OB_FX_ECHO_SYNC, identifier: "echoSync", name: "Echo Sync", min: 0, max: 1, def: 1, unit: OB_UNIT_BOOL, flags: kInt),
  SpecRow(id: OB_FX_ECHO_DIVISION, identifier: "echoDivision", name: "Echo Division", min: 0, max: 7, def: 6, unit: OB_UNIT_INDEXED, flags: kInt),
  SpecRow(id: OB_FX_ECHO_FEEDBACK, identifier: "echoFeedback", name: "Echo Feedback", min: 0, max: 1.15, def: 0.35, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_ECHO_TONE, identifier: "echoTone", name: "Echo Tone", min: 1000, max: 8000, def: 3800, unit: OB_UNIT_HZ, flags: kLog),
  SpecRow(id: OB_FX_ECHO_WOW, identifier: "echoWow", name: "Wow & Flutter", min: 0, max: 1, def: 0.3, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_ECHO_MIX, identifier: "echoMix", name: "Echo Mix", min: 0, max: 1, def: 0.25, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_REVERB_SIZE, identifier: "reverbSize", name: "Size", min: 0, max: 1, def: 0.75, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_REVERB_DECAY, identifier: "reverbDecay", name: "Decay", min: 1, max: 60, def: 9, unit: OB_UNIT_SECONDS, flags: kLog),
  SpecRow(id: OB_FX_REVERB_DAMPING, identifier: "reverbDamping", name: "Damping", min: 0, max: 1, def: 0.35, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_REVERB_MOD, identifier: "reverbMod", name: "Modulation", min: 0, max: 1, def: 0.3, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_REVERB_MIX, identifier: "reverbMix", name: "Reverb Mix", min: 0, max: 1, def: 0.3, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_REVERB_SHIMMER, identifier: "reverbShimmer", name: "Shimmer", min: 0, max: 1, def: 0, unit: OB_UNIT_GENERIC, flags: 0),
  SpecRow(id: OB_FX_REVERB_FREEZE, identifier: "reverbFreeze", name: "Freeze", min: 0, max: 1, def: 0, unit: OB_UNIT_BOOL, flags: kInt),
  SpecRow(id: OB_FX_OUTPUT_GAIN, identifier: "outputGain", name: "Output", min: -24, max: 6, def: 0, unit: OB_UNIT_DB, flags: 0),
]

@Suite("Oblique FX")
struct FXTests {
  // MARK: 1. Parameter table

  @Test func parameterTable() {
    #expect(Int(ob_fx_param_count()) == OB_FX_PARAM_COUNT)
    #expect(spec.count == OB_FX_PARAM_COUNT)
    let h = FXHarness()
    var identifiers = Set<String>()
    for row in spec {
      var info = ObParamInfo()
      #expect(ob_fx_param_info(UInt32(row.id), &info))
      let identifier = String(cString: info.identifier)
      identifiers.insert(identifier)
      #expect(identifier == row.identifier)
      #expect(String(cString: info.name) == row.name)
      #expect(info.min == row.min && info.max == row.max && info.def == row.def, "\(row.identifier)")
      #expect(Int(info.unit) == row.unit && Int(info.flags) == row.flags, "\(row.identifier)")
      #expect(info.def >= info.min && info.def <= info.max)
      #expect(h.get(row.id) == row.def, "\(row.identifier) default after prepare")
    }
    #expect(identifiers.count == OB_FX_PARAM_COUNT)
    var info = ObParamInfo()
    #expect(!ob_fx_param_info(UInt32(OB_FX_PARAM_COUNT), &info))

    // A fresh instance reports defaults before prepare too.
    let raw = ob_fx_create()!
    defer { ob_fx_destroy(raw) }
    for row in spec { #expect(ob_fx_get_param(raw, UInt32(row.id)) == row.def) }

    // set_param clamps, rounds integer parameters and ignores NaN.
    h.set(OB_FX_FILTER_CUTOFF, 1e7)
    #expect(h.get(OB_FX_FILTER_CUTOFF) == 20000)
    h.set(OB_FX_FILTER_CUTOFF, -3)
    #expect(h.get(OB_FX_FILTER_CUTOFF) == 40)
    h.set(OB_FX_ECHO_FEEDBACK, 5)
    #expect(h.get(OB_FX_ECHO_FEEDBACK) == 1.15)
    h.set(OB_FX_OUTPUT_GAIN, -100)
    #expect(h.get(OB_FX_OUTPUT_GAIN) == -24)
    h.set(OB_FX_STUTTER_START_DIV, 2.7)
    #expect(h.get(OB_FX_STUTTER_START_DIV) == 3)
    h.set(OB_FX_ECHO_DIVISION, 99)
    #expect(h.get(OB_FX_ECHO_DIVISION) == 7)
    h.set(fxTempo, .nan)
    #expect(h.get(fxTempo) == 72)
    h.set(fxTempo, .infinity)
    #expect(h.get(fxTempo) == 72)
    ob_fx_set_param(h.fx, UInt32(OB_FX_PARAM_COUNT), 1)  // out of range id: ignored
    #expect(ob_fx_get_param(h.fx, UInt32(OB_FX_PARAM_COUNT)) == 0)
  }

  // MARK: 2. Transparency

  @Test func transparentAtDefaultsWithMixesZero() {
    let h = FXHarness()
    h.dryChain()
    h.reset()
    let n = h.frames(1.0)
    let input = fxSine(n, freq: 440, amplitude: 0.25, sampleRate: h.sampleRate)
    var b = FXStereo(mono: input)
    h.process(&b)
    let settled = h.frames(0.3)..<n
    let changeL = fxDB(fxRMS(b.left, settled) / fxRMS(input, settled))
    let changeR = fxDB(fxRMS(b.right, settled) / fxRMS(input, settled))
    #expect(abs(changeL) < 0.5, "L change \(changeL) dB")
    #expect(abs(changeR) < 0.5, "R change \(changeR) dB")

    // Mixes set to zero from the defaults (no reset): once the smoothing and
    // the reverb/echo tails have settled the chain is transparent too.
    let g = FXHarness()
    var warm = FXStereo(mono: fxSine(g.frames(1), freq: 440, amplitude: 0.25, sampleRate: g.sampleRate))
    g.process(&warm)
    g.dryChain()
    let m = g.frames(4)
    let input2 = fxSine(m, freq: 440, amplitude: 0.25, sampleRate: g.sampleRate, phase: 0.3)
    var b2 = FXStereo(mono: input2)
    g.process(&b2)
    let tail = g.frames(3.5)..<m
    #expect(abs(fxDB(fxRMS(b2.left, tail) / fxRMS(input2, tail))) < 0.5)
  }

  // MARK: 3. Filter

  @Test func filterCutsHighFrequencies() {
    func highBandPower(cutoff: Float) -> Double {
      let h = FXHarness()
      h.dryChain()
      h.set(OB_FX_FILTER_CUTOFF, cutoff)
      h.reset()
      let n = h.frames(0.5)
      var b = FXStereo(mono: fxNoise(n, amplitude: 0.3))
      h.process(&b)
      return fxBandPower(b.left, (n - 8192)..<n, from: 2000, to: 20000, step: 250, sampleRate: h.sampleRate)
    }
    let bright = highBandPower(cutoff: 10000)
    let dark = highBandPower(cutoff: 200)
    let drop = 10 * log10(bright / dark)
    #expect(drop >= 20, "energy above 2 kHz dropped \(drop) dB")
  }

  @Test func fastFilterSweepsAreClickFreeAndFinite() {
    let h = FXHarness()
    h.dryChain()
    h.set(OB_FX_FILTER_RESONANCE, 0.8)
    h.set(OB_FX_FILTER_DRIVE, 0.5)
    h.reset()
    let n = h.frames(6)
    var input = [Float](repeating: 0, count: n)
    for (f, a) in [(110.0, 0.12), (165.0, 0.08), (220.0, 0.08), (330.0, 0.05), (440.0, 0.04)] {
      let s = fxSine(n, freq: f, amplitude: Float(a), sampleRate: h.sampleRate)
      for i in 0..<n { input[i] += s[i] }
    }
    var b = FXStereo(mono: input)
    let tick = h.frames(1.0 / 30.0)
    var lastTick = -1
    h.process(&b, block: 64) { i in
      let k = i / tick
      guard k != lastTick else { return }
      lastTick = k
      // 20 Hz -> 20 kHz in one second and back, updated at 30 Hz.
      let t = Double(i) / h.sampleRate
      let phase = t.truncatingRemainder(dividingBy: 2)
      let x = phase < 1 ? phase : 2 - phase
      h.set(OB_FX_FILTER_CUTOFF, Float(20 * pow(1000, x)))
    }
    #expect(b.allFinite)
    #expect(b.maxAbs <= 1)
    let clicks = fxClicks(b.left, h.frames(0.05)..<n, sampleRate: h.sampleRate)
    #expect(clicks == 0, "\(clicks) clicks during sweeps")
  }

  // MARK: 4. Stutter

  /// 120 BPM at 48 kHz: one beat = 24000 frames, a 1/16 = 6000 frames.
  private func stutterHarness(tighten: Bool) -> FXHarness {
    let h = FXHarness()
    h.dryChain()
    h.set(fxTempo, 120)
    h.set(OB_FX_STUTTER_START_DIV, 2)  // 1/8 = 12000 frames
    h.set(OB_FX_STUTTER_END_DIV, 4)
    h.set(OB_FX_STUTTER_TIGHTEN, tighten ? 1 : 0)
    h.set(OB_FX_STUTTER_MIX, 1)
    h.reset()
    return h
  }

  @Test func stutterLatchesOnTheGridAndLoopsTheSlice() {
    let n = 120_000
    let noise = fxNoise(n, amplitude: 0.4, seed: 99)
    var env = [Float](repeating: 0, count: n)
    for i in 0..<n { env[i] = noise[i] * Float(0.6 + 0.4 * sin(Double(i) * 0.0007)) }

    // Reference run without stutter.
    let ref = stutterHarness(tighten: false)
    var r = FXStereo(mono: env)
    ref.process(&r, block: 100)

    let h = stutterHarness(tighten: false)
    var b = FXStereo(mono: env)
    var meters: [Int: Float] = [:]
    h.process(&b, block: 100) { i in
      if i > 0 { meters[i] = h.meter(OB_FX_METER_STUTTER) }  // state after the block ending at i
      if i == 31_000 { h.set(OB_FX_STUTTER_ACTIVE, 1) }
    }
    // Armed at 31000 (beat 1.29); the next 1/16 grid crossing is 36000 (beat 1.5).
    #expect(meters[31_100] == 1)
    #expect(meters[36_000] == 1, "still waiting just before the grid")
    #expect(meters[36_100] == 2, "repeating from the grid crossing")
    #expect(h.meter(OB_FX_METER_STUTTER_DIV) == 2)

    let engage = 36_000, len = 12_000
    // First repetition = the slice that ended at the engage point.
    var maxErr: Float = 0
    for t in (engage + 500)..<(engage + len - 300) { maxErr = max(maxErr, abs(b.left[t] - r.left[t - len])) }
    #expect(maxErr < 1e-5, "loop content error \(maxErr)")
    // Periodic with the slice length.
    let peak = fxAutocorrelationPeak(b.left, (engage + 500)..<(engage + 40_000), lags: 6000...18000)
    #expect(abs(peak.lag - len) <= len / 100, "period \(peak.lag)")
    #expect(peak.value > 0.95)
  }

  @Test func stutterTightensPerBeatAndExitsToLive() {
    let n = 160_000
    let input = fxNoise(n, amplitude: 0.3, seed: 7)
    let ref = stutterHarness(tighten: true)
    var r = FXStereo(mono: input)
    ref.process(&r, block: 100)

    let h = stutterHarness(tighten: true)
    var b = FXStereo(mono: input)
    var divAt: [Int: Float] = [:]
    let exitAt = 120_000
    h.process(&b, block: 100) { i in
      divAt[i] = h.meter(OB_FX_METER_STUTTER_DIV)
      if i == 31_000 { h.set(OB_FX_STUTTER_ACTIVE, 1) }
      if i == exitAt { h.set(OB_FX_STUTTER_ACTIVE, 0) }
    }
    let e = 36_000
    // Division index: 1/8 for the first beat, 1/16 for the second, then 1/32.
    #expect(divAt[e + 12_000] == 2)
    #expect(divAt[e + 36_000] == 3)
    #expect(divAt[e + 60_000] == 4)
    func periodic(_ range: Range<Int>, _ period: Int) -> Float {
      var err: Float = 0
      for t in range { err = max(err, abs(b.left[t] - b.left[t + period])) }
      return err
    }
    #expect(periodic((e + 500)..<(e + 12_000), 12_000) < 1e-6)
    #expect(periodic((e + 24_500)..<(e + 42_000), 6_000) < 1e-6)
    #expect(periodic((e + 48_500)..<(e + 80_000), 3_000) < 1e-6)
    #expect(h.meter(OB_FX_METER_STUTTER) == 0)
    // After the exit crossfade the output is the live signal again.
    var liveErr: Float = 0
    for t in (exitAt + 600)..<n { liveErr = max(liveErr, abs(b.left[t] - r.left[t])) }
    #expect(liveErr < 1e-6)
  }

  @Test func stutterIsClickFree() {
    let h = FXHarness()
    h.dryChain()
    h.set(fxTempo, 96)
    h.set(OB_FX_STUTTER_START_DIV, 1)
    h.set(OB_FX_STUTTER_END_DIV, 4)
    h.reset()
    let n = h.frames(10)
    let input = fxFadedIn(fxChirp(n, from: 180, to: 900, amplitude: 0.35, sampleRate: h.sampleRate),
                          sampleRate: h.sampleRate)
    var b = FXStereo(mono: input)
    h.process(&b, block: 128) { i in
      // engage/exit repeatedly at odd times (including quick re-engages)
      let t = Double(i) / h.sampleRate
      let cycle = t.truncatingRemainder(dividingBy: 2.3)
      h.set(OB_FX_STUTTER_ACTIVE, cycle < 1.7 ? 1 : 0)
      h.set(OB_FX_STUTTER_MIX, t > 6 ? 0.6 : 1)
    }
    #expect(b.allFinite)
    let clicks = fxClicks(b.left, h.frames(0.05)..<n, sampleRate: h.sampleRate) +
      fxClicks(b.right, h.frames(0.05)..<n, sampleRate: h.sampleRate)
    #expect(clicks == 0, "\(clicks) clicks")
  }
}

extension FXTests {
  // MARK: 5. Grains

  @Test func grainCloudProducesOctavesAndBypassesExactly() {
    let fs = 48_000.0
    let n = Int(fs * 3)
    let input = fxSine(n, freq: 440, amplitude: 0.3, sampleRate: fs)

    let h = FXHarness()
    h.dryChain()
    h.set(OB_FX_GRAIN_AMOUNT, 1)
    h.set(OB_FX_GRAIN_PITCH, 0)
    h.reset()
    var b = FXStereo(mono: input)
    var sawGrains = false
    h.process(&b) { _ in if h.meter(OB_FX_METER_GRAINS) > 0 { sawGrains = true } }
    #expect(b.allFinite)
    #expect(sawGrains)
    #expect(fxRMS(b.left, Int(fs)..<n) > 0.05)

    let p = FXHarness()
    p.dryChain()
    p.set(OB_FX_GRAIN_AMOUNT, 1)
    p.set(OB_FX_GRAIN_PITCH, 1)
    p.set(OB_FX_GRAIN_DENSITY, 20)
    p.reset()
    var o = FXStereo(mono: input)
    p.process(&o)
    let w = Int(fs)..<n
    let f1 = fxGoertzel(o.left, w, freq: 440, sampleRate: fs) + fxGoertzel(o.right, w, freq: 440, sampleRate: fs)
    let up = fxGoertzel(o.left, w, freq: 880, sampleRate: fs) + fxGoertzel(o.right, w, freq: 880, sampleRate: fs)
    let down = fxGoertzel(o.left, w, freq: 220, sampleRate: fs) + fxGoertzel(o.right, w, freq: 220, sampleRate: fs)
    #expect(max(up, down) > 2 * f1, "440: \(f1) 880: \(up) 220: \(down)")
    #expect(up > 0.01 && down > 0.005)

    // Amount 0 is an exact bypass whatever the other grain settings are.
    let a = FXHarness()
    a.dryChain()
    a.reset()
    var x = FXStereo(mono: input)
    a.process(&x)
    let c = FXHarness()
    c.dryChain()
    c.set(OB_FX_GRAIN_SIZE, 55)
    c.set(OB_FX_GRAIN_DENSITY, 39)
    c.set(OB_FX_GRAIN_SPREAD, 1.7)
    c.set(OB_FX_GRAIN_PITCH, 0.9)
    c.reset()
    var y = FXStereo(mono: input)
    c.process(&y, block: 77)
    #expect(x.left == y.left && x.right == y.right)
    #expect(c.meter(OB_FX_METER_GRAINS) == 0)
  }

  @Test func grainAmountFadesInAndOutClickFree() {
    let h = FXHarness()
    h.dryChain()
    h.reset()
    let n = h.frames(7.5)
    var b = FXStereo(mono: fxFadedIn(fxSine(n, freq: 220, amplitude: 0.3, sampleRate: h.sampleRate),
                                     sampleRate: h.sampleRate))
    h.process(&b, block: 64) { i in
      let t = Double(i) / h.sampleRate
      h.set(OB_FX_GRAIN_AMOUNT, t > 1 && t < 4 ? 1 : 0)
    }
    #expect(b.allFinite)
    #expect(fxClicks(b.left, 1000..<n, sampleRate: h.sampleRate) == 0)
    // Back to an exact bypass once the amount has settled at 0 and grains ended.
    #expect(h.meter(OB_FX_METER_GRAINS) == 0)
  }

  // MARK: 6. Echo

  private func echoImpulse(sampleRate fs: Double, configure: (FXHarness) -> Void) -> (FXStereo, Int) {
    let h = FXHarness(sampleRate: fs)
    h.dryChain()
    h.set(OB_FX_ECHO_MIX, 0.5)  // dry stays at unity up to 0.5
    h.set(OB_FX_ECHO_WOW, 0)
    h.set(OB_FX_ECHO_FEEDBACK, 0.5)
    configure(h)
    h.reset()
    var b = FXStereo(count: Int(fs * 2.5))
    b.left[0] = 0.5
    b.right[0] = 0.5
    h.process(&b)
    var dry = 0
    for i in 0..<400 where abs(b.left[i]) > abs(b.left[dry]) { dry = i }
    return (b, dry)
  }

  private func peakIndex(_ x: [Float], _ range: Range<Int>) -> Int {
    var best = range.lowerBound
    for i in range where abs(x[i]) > abs(x[best]) { best = i }
    return best
  }

  @Test func echoRepeatsAtTheDelayTime() {
    let fs = 48_000.0
    // Free-running 250 ms.
    let (b, dry) = echoImpulse(sampleRate: fs) { h in
      h.set(OB_FX_ECHO_SYNC, 0)
      h.set(OB_FX_ECHO_TIME, 250)
    }
    let d = Int(0.25 * fs)
    let first = peakIndex(b.left, (dry + 1000)..<(dry + d + d / 2))
    let second = peakIndex(b.left, (dry + d + d / 2)..<(dry + 2 * d + d / 2))
    #expect(abs(first - dry - d) <= 2, "first repeat at \(first - dry)")
    #expect(abs(second - dry - 2 * d) <= 3, "second repeat at \(second - dry)")
    #expect(abs(b.left[first]) > 0.1)
    #expect(abs(b.left[second]) < abs(b.left[first]))

    // Synced: 1/4 note at 72 BPM = 0.8333 s.
    let (s, sdry) = echoImpulse(sampleRate: fs) { h in
      h.set(OB_FX_ECHO_SYNC, 1)
      h.set(OB_FX_ECHO_DIVISION, 5)
      h.set(fxTempo, 72)
    }
    let sd = Int((60.0 / 72.0 * fs).rounded())
    let sfirst = peakIndex(s.left, (sdry + 1000)..<(sdry + sd + sd / 2))
    #expect(abs(sfirst - sdry - sd) <= 2, "synced repeat at \(sfirst - sdry), want \(sd)")

    // 1/8 triplet at 72 BPM = 0.2778 s.
    let (t, tdry) = echoImpulse(sampleRate: fs) { h in
      h.set(OB_FX_ECHO_SYNC, 1)
      h.set(OB_FX_ECHO_DIVISION, 1)
    }
    let td = Int((60.0 / 72.0 / 3.0 * fs).rounded())
    let tfirst = peakIndex(t.left, (tdry + 1000)..<(tdry + td + td / 2))
    #expect(abs(tfirst - tdry - td) <= 2)
  }

  @Test func echoRunawayStaysBounded() {
    let h = FXHarness()
    h.set(OB_FX_ECHO_FEEDBACK, 1.15)
    h.set(OB_FX_ECHO_MIX, 0.7)
    h.set(OB_FX_ECHO_SYNC, 0)
    h.set(OB_FX_ECHO_TIME, 180)
    h.set(OB_FX_ECHO_WOW, 0.8)
    h.set(OB_FX_REVERB_MIX, 0.2)
    h.reset()
    let n = h.frames(30)
    var input = fxNoise(n, amplitude: 0.5, seed: 3)
    for i in h.frames(1)..<n { input[i] = 0 }
    var b = FXStereo(mono: input)
    var maxGR: Float = 0
    h.process(&b, block: 512) { i in
      maxGR = max(maxGR, h.meter(OB_FX_METER_LIMITER_GR))
      // move the time around too (tape glide under runaway)
      if i % 48_000 == 0 { h.set(OB_FX_ECHO_TIME, Float(120 + (i / 48_000 % 5) * 90)) }
    }
    #expect(b.allFinite)
    let ceiling = Float(pow(10.0, -0.3 / 20.0))
    #expect(b.maxAbs <= ceiling + 1e-4)
    // still self-oscillating at the end (the runaway is sustained, not killed)
    #expect(fxRMS(b.left, (n - h.frames(1))..<n) > 0.01)
    #expect(h.meter(OB_FX_METER_SAFETY_TRIPS) == 0)
  }

  // MARK: 7. Reverb

  private func reverbImpulse(decay: Float, sampleRate fs: Double = 48_000) -> Double {
    let h = FXHarness(sampleRate: fs)
    h.dryChain()
    h.set(OB_FX_REVERB_MIX, 1)
    h.set(OB_FX_REVERB_DECAY, decay)
    h.reset()
    var b = FXStereo(count: Int(fs * (Double(decay) * 0.75 + 0.5)))
    b.left[0] = 0.5
    b.right[0] = 0.5
    h.process(&b, block: 512)
    return fxRT60(b.left, b.right, 0..<b.count, sampleRate: fs)
  }

  @Test func reverbDecaysPerRT60() {
    for decay: Float in [2, 4, 9] {
      let rt = reverbImpulse(decay: decay)
      let ratio = rt / Double(decay)
      #expect(ratio > 0.7 && ratio < 1.3, "decay \(decay): RT60 \(rt)")
    }
  }

  @Test func freezeHoldsAndUnfreezeDecays() {
    let h = FXHarness()
    h.dryChain()
    h.set(OB_FX_REVERB_MIX, 1)
    h.reset()
    let fs = h.sampleRate
    var feed = FXStereo(left: fxNoise(h.frames(2), amplitude: 0.3, seed: 1),
                        right: fxNoise(h.frames(2), amplitude: 0.3, seed: 2))
    h.process(&feed)
    h.set(OB_FX_REVERB_FREEZE, 1)
    // keep playing briefly while the freeze engages: the input must not get in
    var more = FXStereo(left: fxNoise(h.frames(0.3), amplitude: 0.3, seed: 5),
                        right: fxNoise(h.frames(0.3), amplitude: 0.3, seed: 6))
    h.process(&more)
    #expect(h.meter(OB_FX_METER_FREEZE) == 1)
    let held = h.renderSilence(h.frames(10.5))
    let ref = fxRMS(held.left, Int(fs * 0.5)..<Int(fs * 1.5))
    #expect(ref > 1e-3)
    for s in stride(from: 1.5, to: 10.5, by: 1.0) {
      let level = fxRMS(held.left, Int(fs * s)..<Int(fs * (s + 1)))
      #expect(abs(fxDB(level / ref)) < 3, "frozen level at \(s) s: \(fxDB(level / ref)) dB")
    }
    h.set(OB_FX_REVERB_FREEZE, 0)
    let after = h.renderSilence(h.frames(6))
    #expect(h.meter(OB_FX_METER_FREEZE) == 0)
    let late = fxRMS(after.left, Int(fs * 5)..<Int(fs * 6))
    #expect(fxDB(late / ref) < -20, "unfrozen level after 5 s: \(fxDB(late / ref)) dB")
  }

  @Test func freezeLetsTheDryThrough() {
    let h = FXHarness()
    h.dryChain()
    h.set(OB_FX_REVERB_MIX, 0.3)
    h.set(OB_FX_REVERB_FREEZE, 1)
    h.reset()
    let n = h.frames(1)
    let input = fxSine(n, freq: 330, amplitude: 0.3, sampleRate: h.sampleRate)
    var b = FXStereo(mono: input)
    h.process(&b)
    let dryGain = cos(0.3 * Double.pi / 2)
    let got = fxRMS(b.left, h.frames(0.5)..<n) / fxRMS(input, h.frames(0.5)..<n)
    #expect(abs(fxDB(got / dryGain)) < 0.5)
  }

  @Test func shimmerAddsTheOctave() {
    func octaveEnergy(shimmer: Float) -> (Double, Double) {
      let h = FXHarness()
      h.dryChain()
      h.set(OB_FX_REVERB_MIX, 1)
      h.set(OB_FX_REVERB_SHIMMER, shimmer)
      h.reset()
      let n = h.frames(8)
      var b = FXStereo(mono: fxSine(n, freq: 440, amplitude: 0.2, sampleRate: h.sampleRate))
      h.process(&b, block: 512)
      let w = (n - h.frames(2))..<n
      return (fxGoertzel(b.left, w, freq: 440, sampleRate: h.sampleRate),
              fxBandPower(b.left, w, from: 860, to: 900, step: 5, sampleRate: h.sampleRate).squareRoot())
    }
    let (f0, o0) = octaveEnergy(shimmer: 0)
    let (f1, o1) = octaveEnergy(shimmer: 1)
    #expect(f0 > 0.005 && f1 > 0.005)
    #expect(fxDB(o1 / max(o0, 1e-9)) > 10, "octave: \(o0) -> \(o1)")
  }

  @Test func shimmerDecay60FreezeTogglingStaysStable() {
    let h = FXHarness()
    h.set(OB_FX_REVERB_MIX, 0.6)
    h.set(OB_FX_REVERB_SHIMMER, 1)
    h.set(OB_FX_REVERB_DECAY, 60)
    h.set(OB_FX_REVERB_SIZE, 1)
    h.reset()
    let n = h.frames(30)
    var input = fxNoise(n, amplitude: 0.15, seed: 11)
    let tone = fxSine(n, freq: 261.6, amplitude: 0.2, sampleRate: h.sampleRate)
    for i in 0..<n { input[i] = i < h.frames(20) ? input[i] + tone[i] : 0 }
    var b = FXStereo(mono: input)
    var maxGR: Float = 0
    h.process(&b, block: 256) { i in
      let t = Double(i) / h.sampleRate
      h.set(OB_FX_REVERB_FREEZE, Int(t / 2.5) % 2 == 1 ? 1 : 0)
      maxGR = max(maxGR, h.meter(OB_FX_METER_LIMITER_GR))
    }
    #expect(b.allFinite)
    #expect(b.maxAbs <= 1)
    #expect(h.meter(OB_FX_METER_SAFETY_TRIPS) == 0)
    #expect(maxGR < 12, "limiter working hard: \(maxGR) dB")
    // No runaway: the last 5 s (input stopped) are not louder than the input phase.
    let during = fxRMS(b.left, h.frames(10)..<h.frames(20))
    let after = fxRMS(b.left, h.frames(25)..<n)
    #expect(after < during * 1.5)
  }

  // MARK: 8. Limiter

  @Test func limiterHoldsTheCeiling() {
    let h = FXHarness()
    h.dryChain()
    h.set(OB_FX_OUTPUT_GAIN, 6)
    h.set(OB_FX_FILTER_DRIVE, 0)
    h.reset()
    let n = h.frames(2)
    // +12 dB over full scale after the output gain: 0.5 * 4 at the limiter
    var input = fxSine(n, freq: 100, amplitude: 1.0, sampleRate: h.sampleRate)
    let burst = fxNoise(n, amplitude: 1.0, seed: 17)
    for i in h.frames(1)..<n { input[i] = burst[i] }
    var b = FXStereo(left: input.map { $0 * 2 }, right: input.map { $0 * 2 })
    var gr: Float = 0
    h.process(&b, block: 128) { _ in gr = max(gr, h.meter(OB_FX_METER_LIMITER_GR)) }
    let ceiling = Float(pow(10.0, -0.3 / 20.0))
    #expect(b.maxAbs <= ceiling + 1e-5, "peak \(b.maxAbs)")
    #expect(gr > 3, "gain reduction meter \(gr) dB")
    #expect(h.meter(OB_FX_METER_LIMITER_GR) >= 0)
    #expect(fxRMS(b.left, h.frames(0.2)..<h.frames(1)) > 0.4)
  }
}

private struct SendableFX: @unchecked Sendable {
  let fx: OpaquePointer
}

/// Small deterministic RNG for scripted parameter changes.
private struct ScriptRNG {
  var state: UInt64
  mutating func next() -> Double {
    state = state &* 6364136223846793005 &+ 1442695040888963407
    return Double(state >> 11) / Double(1 << 53)
  }
}

private func randomValue(_ id: Int, _ rng: inout ScriptRNG) -> Float {
  if id == fxTempo { return 40 + Float(rng.next()) * 160 }
  var info = ObParamInfo()
  _ = ob_fx_param_info(UInt32(id), &info)
  let u = rng.next()
  if info.flags & UInt32(OB_PARAM_LOG) != 0 {
    return Float(Double(info.min) * pow(Double(info.max) / Double(info.min), u))
  }
  return info.min + Float(u) * (info.max - info.min)
}

extension FXTests {
  // MARK: 9. Fuzz

  @Test func fuzzRandomParametersEveryBlock() {
    let fs = 48_000.0
    let h = FXHarness(sampleRate: fs, maxFrames: 512)
    let n = Int(fs * 60)
    var b = FXStereo(left: fxNoise(n, amplitude: 0.3, seed: 21), right: fxNoise(n, amplitude: 0.3, seed: 22))
    let tone = fxSine(n, freq: 196, amplitude: 0.4, sampleRate: fs)
    for i in 0..<n {
      b.left[i] += tone[i]
      b.right[i] -= tone[i]
    }
    var rng = ScriptRNG(state: 0xC0FFEE)
    var worst: Float = 0
    var finite = true
    b.left.withUnsafeMutableBufferPointer { lp in
      b.right.withUnsafeMutableBufferPointer { rp in
        var i = 0
        while i < n {
          for id in 0..<OB_FX_PARAM_COUNT { h.set(id, randomValue(id, &rng)) }
          let block = min(n - i, 1 + Int(rng.next() * 512))
          h.processBlock(lp.baseAddress! + i, rp.baseAddress! + i, block)
          for k in i..<(i + block) {
            let l = lp[k], r = rp[k]
            if !l.isFinite || !r.isFinite { finite = false }
            worst = max(worst, max(abs(l), abs(r)))
          }
          i += block
        }
      }
    }
    #expect(finite)
    #expect(worst <= 1.0)
  }

  // MARK: 10. Block-size invariance

  @Test func blockSizeInvariance() {
    let maxFrames = 4096
    let segment = 28_672  // lcm(7, 4096): a boundary for every block size tested
    let segments = 8
    let n = segment * segments
    let fs = 48_000.0
    let noise = fxNoise(n, amplitude: 0.2, seed: 5)
    let chirp = fxChirp(n, from: 150, to: 1200, amplitude: 0.3, sampleRate: fs)
    var input = [Float](repeating: 0, count: n)
    for i in 0..<n { input[i] = noise[i] + chirp[i] }

    // Scripted changes applied at segment boundaries (identical for every run).
    var rng = ScriptRNG(state: 42)
    var script: [[(Int, Float)]] = []
    let moving = [OB_FX_FILTER_CUTOFF, OB_FX_FILTER_RESONANCE, OB_FX_GRAIN_SIZE, OB_FX_GRAIN_DENSITY,
                  OB_FX_GRAIN_PITCH, OB_FX_ECHO_TIME, OB_FX_ECHO_FEEDBACK, OB_FX_ECHO_TONE,
                  OB_FX_REVERB_SIZE, OB_FX_REVERB_DECAY, OB_FX_REVERB_SHIMMER, fxTempo, OB_FX_OUTPUT_GAIN]
    for k in 0..<segments {
      var changes: [(Int, Float)] = []
      for id in moving { changes.append((id, randomValue(id, &rng))) }
      changes.append((OB_FX_ECHO_FEEDBACK, min(changes.first { $0.0 == OB_FX_ECHO_FEEDBACK }!.1, 0.9)))
      changes.append((OB_FX_STUTTER_ACTIVE, k % 3 == 1 ? 1 : 0))
      changes.append((OB_FX_REVERB_FREEZE, k == 5 ? 1 : 0))
      changes.append((OB_FX_ECHO_SYNC, k % 2 == 0 ? 1 : 0))
      changes.append((OB_FX_GRAIN_AMOUNT, k == 0 ? 0 : Float(0.3 + 0.1 * Double(k))))
      script.append(changes)
    }

    func run(block: Int) -> FXStereo {
      let h = FXHarness(sampleRate: fs, maxFrames: maxFrames)
      h.set(OB_FX_ECHO_MIX, 0.5)
      h.set(OB_FX_REVERB_MIX, 0.4)
      h.set(OB_FX_STUTTER_START_DIV, 3)
      h.reset()
      var b = FXStereo(mono: input)
      h.process(&b, block: block) { i in
        if i % segment == 0 { for (id, v) in script[i / segment] { h.set(id, v) } }
      }
      return b
    }
    let ref = run(block: 1)
    #expect(ref.allFinite)
    #expect(fxRMS(ref.left) > 0.01)
    for block in [7, 64, 512, maxFrames] {
      let out = run(block: block)
      var diff: Float = 0
      for i in 0..<n { diff = max(diff, max(abs(out.left[i] - ref.left[i]), abs(out.right[i] - ref.right[i]))) }
      #expect(diff <= 1e-6, "block \(block): max difference \(diff)")
    }
  }

  // MARK: 11. Sample rates

  @Test(arguments: [44_100.0, 48_000.0, 96_000.0])
  func sampleRatesKeepTimingInSeconds(fs: Double) {
    let (b, dry) = echoImpulse(sampleRate: fs) { h in
      h.set(OB_FX_ECHO_SYNC, 0)
      h.set(OB_FX_ECHO_TIME, 250)
    }
    let d = Int((0.25 * fs).rounded())
    let first = peakIndex(b.left, (dry + d / 2)..<(dry + d + d / 2))
    #expect(abs(first - dry - d) <= 2, "\(fs): repeat at \(first - dry), want \(d)")
    let rt = reverbImpulse(decay: 4, sampleRate: fs)
    #expect(rt > 2.8 && rt < 5.2, "\(fs): RT60 \(rt)")
  }

  @Test func reverbDecayMatchesAcrossSampleRates() {
    let rts = [44_100.0, 48_000.0, 96_000.0].map { reverbImpulse(decay: 3, sampleRate: $0) }
    let lo = rts.min()!, hi = rts.max()!
    #expect(hi / lo < 1.1, "RT60s \(rts)")
  }

  // MARK: 12. Silence

  @Test func silenceGivesExactZeros() {
    let h = FXHarness()
    let quiet = h.renderSilence(h.frames(5))
    #expect(quiet.left.allSatisfy { $0 == 0 } && quiet.right.allSatisfy { $0 == 0 })

    // Play a phrase at the defaults, then silence: after the reported tail the
    // output is exactly 0.0 (tails are gated below -140 dBFS, denormals flushed).
    let g = FXHarness()
    let n = g.frames(1.5)
    var phrase = FXStereo(mono: fxSine(n, freq: 220, amplitude: 0.4, sampleRate: g.sampleRate))
    let noise = fxNoise(n, amplitude: 0.1, seed: 8)
    for i in 0..<n { phrase.left[i] += noise[i] }
    g.process(&phrase)
    let tail = g.tailSeconds
    #expect(tail > 5 && tail <= 60)
    let rest = g.renderSilence(g.frames(tail + 1), block: 512)
    let last = (rest.count - g.frames(1))..<rest.count
    #expect(last.allSatisfy { rest.left[$0] == 0 && rest.right[$0] == 0 })
    #expect(fxPeak(rest.left, 0..<g.frames(1)) > 1e-3, "the tail was audible to begin with")
  }

  // MARK: 13. Panic

  @Test func panicClearsTailsImmediately() {
    let h = FXHarness()
    h.set(OB_FX_REVERB_MIX, 0.6)
    h.set(OB_FX_REVERB_DECAY, 20)
    h.set(OB_FX_ECHO_MIX, 0.5)
    h.set(OB_FX_ECHO_FEEDBACK, 0.9)
    h.set(OB_FX_GRAIN_AMOUNT, 0.5)
    h.reset()
    var b = FXStereo(mono: fxNoise(h.frames(1), amplitude: 0.4))
    h.process(&b)
    let before = h.renderSilence(1024)
    #expect(fxPeak(before.left) > 1e-3)
    h.panic()
    let after = h.renderSilence(h.frames(2))
    #expect(after.left.allSatisfy { $0 == 0 } && after.right.allSatisfy { $0 == 0 })
    #expect(h.meter(OB_FX_METER_SAFETY_TRIPS) == 0)
    // and it keeps working afterwards
    var again = FXStereo(mono: fxSine(h.frames(0.5), freq: 300, amplitude: 0.3, sampleRate: h.sampleRate))
    h.process(&again)
    #expect(fxRMS(again.left) > 0.05)
  }

  // MARK: 14. Performance

  @Test func performanceSixtySecondsFullyLoaded() {
    let fs = 48_000.0
    let h = FXHarness(sampleRate: fs, maxFrames: 512)
    h.set(OB_FX_GRAIN_AMOUNT, 1)
    h.set(OB_FX_GRAIN_DENSITY, 40)
    h.set(OB_FX_GRAIN_SIZE, 400)
    h.set(OB_FX_REVERB_SHIMMER, 0.6)
    h.set(OB_FX_REVERB_MIX, 0.5)
    h.set(OB_FX_ECHO_MIX, 0.8)
    h.set(OB_FX_FILTER_CUTOFF, 2500)
    h.set(OB_FX_FILTER_RESONANCE, 0.5)
    h.reset()
    let n = Int(fs * 60)
    var b = FXStereo(left: fxNoise(n, amplitude: 0.2, seed: 1), right: fxNoise(n, amplitude: 0.2, seed: 2))
    let block = 256
    let clock = ContinuousClock()
    var toggles = 0
    let elapsed = clock.measure {
      b.left.withUnsafeMutableBufferPointer { lp in
        b.right.withUnsafeMutableBufferPointer { rp in
          var i = 0
          while i < n {
            if i % Int(fs * 2) < block {
              toggles += 1
              ob_fx_set_param(h.fx, UInt32(OB_FX_STUTTER_ACTIVE), Float(toggles % 2))
            }
            h.processBlock(lp.baseAddress! + i, rp.baseAddress! + i, block)
            i += block
          }
        }
      }
    }
    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
    print("Oblique FX: 60 s of fully loaded 48 kHz stereo processed in \(String(format: "%.3f", seconds)) s")
    #expect(seconds < 3.0)
    #expect(b.allFinite)
    #expect(toggles >= 29)
  }

  // MARK: Safety, meters, tail, click-free parameter moves

  @Test func nanInputTripsTheSafetyAndFadesBackIn() {
    let h = FXHarness()
    let n = h.frames(0.5)
    var b = FXStereo(mono: fxSine(n, freq: 440, amplitude: 0.3, sampleRate: h.sampleRate))
    b.left[300] = .nan
    b.right[301] = .infinity
    h.process(&b, block: 256)
    #expect(b.allFinite)
    #expect(h.meter(OB_FX_METER_SAFETY_TRIPS) == 1)
    #expect(fxPeak(b.left, 0..<256) > 0.1, "blocks before the trip are untouched")
    #expect(fxPeak(b.left, 256..<512) == 0, "the tripping block is silenced")
    // fade back in over ~50 ms: quiet right after the trip, full level later
    let early = fxRMS(b.left, 512..<(512 + 480))
    let late = fxRMS(b.left, h.frames(0.3)..<n)
    #expect(early < late * 0.5)
    #expect(late > 0.1)
  }

  @Test func metersAndTempoClock() {
    let h = FXHarness()
    h.dryChain()
    h.set(fxTempo, 120)
    h.reset()
    var b = FXStereo(mono: fxSine(60_000, freq: 440, amplitude: 0.5, sampleRate: h.sampleRate))
    h.process(&b, block: 100)
    // 60000 frames at 120 BPM = 2.5 beats
    #expect(abs(h.meter(OB_FX_METER_BEAT_PHASE) - 0.5) < 1e-3)
    #expect(h.meter(OB_FX_METER_BEAT) == 2)
    #expect(h.meter(OB_FX_METER_PEAK_L) > 0.3 && h.meter(OB_FX_METER_PEAK_L) <= 1)
    #expect(h.meter(OB_FX_METER_STUTTER) == 0)
    #expect(h.meter(OB_FX_METER_FREEZE) == 0)
    #expect(h.meter(OB_FX_METER_LIMITER_GR) == 0)
    _ = h.renderSilence(h.frames(1.5))
    #expect(h.meter(OB_FX_METER_PEAK_L) < 0.1, "peak meter released")
    // 16 beats wrap
    _ = h.renderSilence(24_000 * 16 - 60_000 - h.frames(1.5) + 24_000 * 3)
    #expect(h.meter(OB_FX_METER_BEAT) == 3)
    #expect(ob_fx_meter(h.fx, UInt32(OB_FX_METER_COUNT)) == 0)
  }

  @Test func tailSeconds() {
    let h = FXHarness()
    let def = h.tailSeconds
    #expect(def > 9 && def <= 60)
    h.set(OB_FX_REVERB_FREEZE, 1)
    #expect(h.tailSeconds == 60)
    h.set(OB_FX_REVERB_FREEZE, 0)
    h.set(OB_FX_STUTTER_ACTIVE, 1)
    #expect(h.tailSeconds == 60)
    h.set(OB_FX_STUTTER_ACTIVE, 0)
    h.dryChain()
    #expect(h.tailSeconds < 1)
    h.set(OB_FX_REVERB_MIX, 0.5)
    h.set(OB_FX_REVERB_DECAY, 2)
    let short = h.tailSeconds
    h.set(OB_FX_REVERB_DECAY, 20)
    #expect(h.tailSeconds > short)
  }

  @Test func parameterMovesAreClickFree() {
    let h = FXHarness()
    h.set(OB_FX_REVERB_MIX, 0.5)
    h.set(OB_FX_ECHO_MIX, 0.4)
    h.set(OB_FX_ECHO_SYNC, 0)
    h.reset()
    let n = h.frames(12)
    let input = fxFadedIn(fxChirp(n, from: 200, to: 500, amplitude: 0.3, sampleRate: h.sampleRate),
                          sampleRate: h.sampleRate)
    var b = FXStereo(mono: input)
    let tick = h.frames(1.0 / 30.0)
    var last = -1
    h.process(&b, block: 64) { i in
      let k = i / tick
      guard k != last else { return }
      last = k
      let t = Double(i) / h.sampleRate
      // hand-tracking style: ~30 updates per second, deliberately jumpy
      h.set(OB_FX_REVERB_SIZE, Float(0.5 + 0.5 * sin(t * 3.1)))
      h.set(OB_FX_ECHO_TIME, Float(t.truncatingRemainder(dividingBy: 3) < 1.5 ? 90 : 700))
      h.set(OB_FX_ECHO_FEEDBACK, Float(0.3 + 0.3 * sin(t * 1.7)))
      h.set(OB_FX_OUTPUT_GAIN, Float(-6 + 6 * sin(t * 2.3)))
      h.set(OB_FX_REVERB_FREEZE, t.truncatingRemainder(dividingBy: 4) > 2.5 ? 1 : 0)
      h.set(OB_FX_REVERB_MIX, Float(0.3 + 0.3 * sin(t * 0.9)))
      h.set(OB_FX_GRAIN_AMOUNT, Float(max(0, sin(t * 0.7))))
      h.set(OB_FX_ECHO_SYNC, t > 8 ? 1 : 0)
      h.set(OB_FX_ECHO_DIVISION, Float(Int(t) % 8))
    }
    #expect(b.allFinite)
    let clicks = fxClicks(b.left, h.frames(0.05)..<n, sampleRate: h.sampleRate)
    #expect(clicks == 0, "\(clicks) clicks")
  }
}

extension FXTests {
  // MARK: Robustness and test-helper sanity

  @Test func clickDetectorFindsRealClicks() {
    let fs = 48_000.0
    var x = fxChirp(48_000, from: 180, to: 900, amplitude: 0.35, sampleRate: fs)
    #expect(fxClicks(x, 100..<x.count, sampleRate: fs) == 0)
    // a 0.05 step (about -26 dBFS) is a clearly audible click
    for i in 20_000..<x.count { x[i] += 0.05 }
    #expect(fxClicks(x, 100..<x.count, sampleRate: fs) >= 1)
    var y = fxChirp(48_000, from: 180, to: 900, amplitude: 0.35, sampleRate: fs)
    y[30_000] = -y[30_000]  // single-sample polarity glitch
    #expect(fxClicks(y, 100..<y.count, sampleRate: fs) >= 1)
  }

  @Test func unpreparedAndRepreparedInstancesBehave() {
    let raw = ob_fx_create()!
    defer { ob_fx_destroy(raw) }
    var l: [Float] = [0.5, -2, .nan, 0.25]
    var r: [Float] = [0.1, 3, .infinity, -0.25]
    ob_fx_process(raw, &l, &r, 4, nil)  // before prepare: clamped pass-through
    #expect(l == [0.5, -1, 0, 0.25] && r == [0.1, 1, 0, -0.25])
    #expect(ob_fx_tail_seconds(raw) > 0)
    ob_fx_panic(raw)
    ob_fx_reset(raw)

    for fs in [96_000.0, 44_100.0, 48_000.0] {
      ob_fx_prepare(raw, fs, 256)
      // more frames than max_frames must still be safe
      var a = fxSine(4096, freq: 220, amplitude: 0.3, sampleRate: fs)
      var b = a
      ob_fx_process(raw, &a, &b, 4096, nil)
      #expect(fxAllFinite(a) && fxAllFinite(b))
      #expect(fxRMS(a, 2048..<4096) > 0.1)
    }
    ob_fx_destroy(ob_fx_create())  // create/destroy without prepare
  }

  @Test func parametersFromAnotherThreadWhileRendering() async {
    let h = FXHarness(sampleRate: 48_000, maxFrames: 256)
    h.set(OB_FX_GRAIN_AMOUNT, 0.5)
    h.reset()
    let box = SendableFX(fx: h.fx)  // the C API is documented thread-safe for these calls
    let n = 48_000 * 3
    var b = FXStereo(mono: fxNoise(n, amplitude: 0.3))
    let writer = Task.detached {
      let fx = box.fx
      var rng = ScriptRNG(state: 77)
      for _ in 0..<20_000 {
        for id in 0..<OB_FX_PARAM_COUNT { ob_fx_set_param(fx, UInt32(id), randomValue(id, &rng)) }
        _ = ob_fx_meter(fx, UInt32(OB_FX_METER_PEAK_L))
        _ = ob_fx_tail_seconds(fx)
      }
    }
    h.process(&b, block: 256)
    await writer.value
    #expect(b.allFinite)
    #expect(b.maxAbs <= 1)
  }
}
