import Foundation
import ObliqueDSP

// Helpers for the FX tests. Everything module-visible is prefixed `fx`/`FX`
// so it cannot clash with other test files in the ObliqueDSPTests module.

/// A stereo buffer processed in place by the FX.
struct FXStereo {
  var left: [Float]
  var right: [Float]

  init(count: Int) {
    left = [Float](repeating: 0, count: count)
    right = [Float](repeating: 0, count: count)
  }

  init(left: [Float], right: [Float]) {
    self.left = left
    self.right = right
  }

  init(mono: [Float]) {
    left = mono
    right = mono
  }

  var count: Int { left.count }

  var allFinite: Bool { fxAllFinite(left) && fxAllFinite(right) }

  var maxAbs: Float { max(fxPeak(left), fxPeak(right)) }
}

/// Pseudo parameter id for the tempo of the harness's clock (the FX follow the engine's clock).
let fxTempo = -1

/// Owns one ObFX instance and the musical clock it is processed against (beats counted from
/// integer frames, like the transport, so block sizes never change the timing).
final class FXHarness {
  let fx: OpaquePointer
  let sampleRate: Double
  let maxFrames: Int
  private(set) var tempo: Float = 72
  private var clock = ObClock()
  private var frame = 0
  private var anchorFrame = 0
  private var anchorBeat = 0.0

  init(sampleRate: Double = 48_000, maxFrames: Int = 512) {
    fx = ob_fx_create()!
    self.sampleRate = sampleRate
    self.maxFrames = maxFrames
    ob_fx_prepare(fx, sampleRate, UInt32(maxFrames))
    ob_clock_init(&clock, tempo, sampleRate, 0)
  }

  deinit { ob_fx_destroy(fx) }

  func set(_ id: Int, _ value: Float) {
    guard id == fxTempo else { return ob_fx_set_param(fx, UInt32(id), value) }
    guard value.isFinite else { return }
    anchorBeat += Double(frame - anchorFrame) * clock.beats_per_frame
    anchorFrame = frame
    tempo = min(max(value, 40), 200)
    clock.tempo = tempo
    clock.beats_per_frame = Double(tempo) / (60 * sampleRate)
  }

  func get(_ id: Int) -> Float { id == fxTempo ? tempo : ob_fx_get_param(fx, UInt32(id)) }
  func meter(_ id: Int) -> Float { ob_fx_meter(fx, UInt32(id)) }

  func reset() {
    ob_fx_reset(fx)
    frame = 0
    anchorFrame = 0
    anchorBeat = 0
  }

  /// Processes one block in place, the clock moving on with it.
  func processBlock(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ frames: Int) {
    clock.beat = anchorBeat + Double(frame - anchorFrame) * clock.beats_per_frame
    clock.frames = UInt32(frames)
    ob_fx_process(fx, left, right, UInt32(frames), &clock)
    frame += frames
  }
  func panic() { ob_fx_panic(fx) }
  var tailSeconds: Double { ob_fx_tail_seconds(fx) }

  func frames(_ seconds: Double) -> Int { Int((seconds * sampleRate).rounded()) }

  /// Silences grains, echo and reverb (the filter stays at its open default).
  func dryChain() {
    set(OB_FX_GRAIN_AMOUNT, 0)
    set(OB_FX_ECHO_MIX, 0)
    set(OB_FX_REVERB_MIX, 0)
  }

  /// Processes `buffer` in place in blocks of `block` frames (clamped to maxFrames).
  /// `before` runs at every block start with the absolute frame index.
  func process(_ buffer: inout FXStereo, block: Int = 256, before: ((Int) -> Void)? = nil) {
    let n = buffer.count
    let step = max(1, min(block, maxFrames))
    buffer.left.withUnsafeMutableBufferPointer { lp in
      buffer.right.withUnsafeMutableBufferPointer { rp in
        var i = 0
        while i < n {
          before?(i)
          let b = min(step, n - i)
          processBlock(lp.baseAddress! + i, rp.baseAddress! + i, b)
          i += b
        }
      }
    }
  }

  /// Processes `count` frames of silence and returns the output.
  func renderSilence(_ count: Int, block: Int = 256) -> FXStereo {
    var buffer = FXStereo(count: count)
    process(&buffer, block: block)
    return buffer
  }
}

// MARK: - Signals

/// Deterministic xorshift32 noise in [-amplitude, amplitude).
func fxNoise(_ count: Int, amplitude: Float = 0.5, seed: UInt32 = 0x1234_5678) -> [Float] {
  var state = seed == 0 ? 1 : seed
  var out = [Float](repeating: 0, count: count)
  out.withUnsafeMutableBufferPointer { p in
    for i in 0..<count {
      state ^= state << 13
      state ^= state >> 17
      state ^= state << 5
      p[i] = (Float(state >> 8) / 16_777_216 * 2 - 1) * amplitude
    }
  }
  return out
}

func fxSine(_ count: Int, freq: Double, amplitude: Float, sampleRate: Double, phase: Double = 0) -> [Float] {
  var out = [Float](repeating: 0, count: count)
  let w = 2 * Double.pi * freq / sampleRate
  out.withUnsafeMutableBufferPointer { p in
    for i in 0..<count { p[i] = amplitude * Float(sin(w * Double(i) + phase)) }
  }
  return out
}

/// Linear chirp from f0 to f1 over the whole buffer.
func fxChirp(_ count: Int, from f0: Double, to f1: Double, amplitude: Float, sampleRate: Double) -> [Float] {
  var out = [Float](repeating: 0, count: count)
  let duration = Double(count) / sampleRate
  let k = (f1 - f0) / duration
  out.withUnsafeMutableBufferPointer { p in
    for i in 0..<count {
      let t = Double(i) / sampleRate
      p[i] = amplitude * Float(sin(2 * Double.pi * (f0 * t + 0.5 * k * t * t)))
    }
  }
  return out
}

/// Raised-cosine fade-in, so that effects replaying the start of a test signal
/// (echo, stutter, grains) do not replay an abrupt onset.
func fxFadedIn(_ x: [Float], seconds: Double = 0.02, sampleRate: Double) -> [Float] {
  var out = x
  let n = min(x.count, Int(seconds * sampleRate))
  for i in 0..<n { out[i] *= Float(0.5 - 0.5 * cos(Double.pi * Double(i) / Double(n))) }
  return out
}

// MARK: - Analysis

func fxAllFinite(_ x: [Float]) -> Bool {
  x.withUnsafeBufferPointer { p in
    for v in p where !v.isFinite { return false }
    return true
  }
}

func fxPeak(_ x: [Float], _ range: Range<Int>? = nil) -> Float {
  let r = range ?? 0..<x.count
  return x.withUnsafeBufferPointer { p in
    var m: Float = 0
    for i in r { m = max(m, abs(p[i])) }
    return m
  }
}

func fxRMS(_ x: [Float], _ range: Range<Int>? = nil) -> Double {
  let r = range ?? 0..<x.count
  guard !r.isEmpty else { return 0 }
  return x.withUnsafeBufferPointer { p in
    var s = 0.0
    for i in r { s += Double(p[i]) * Double(p[i]) }
    return (s / Double(r.count)).squareRoot()
  }
}

func fxDB(_ v: Double) -> Double { 20 * log10(max(v, 1e-30)) }

/// Hann-windowed Goertzel amplitude of `freq` over `range`.
func fxGoertzel(_ x: [Float], _ range: Range<Int>, freq: Double, sampleRate: Double) -> Double {
  let n = range.count
  let w = 2 * Double.pi * freq / sampleRate
  let c = 2 * cos(w)
  return x.withUnsafeBufferPointer { p in
    var s1 = 0.0, s2 = 0.0
    let lo = range.lowerBound
    let wstep = 2 * Double.pi / Double(n - 1)
    for i in 0..<n {
      let hann = 0.5 - 0.5 * cos(wstep * Double(i))
      let s0 = Double(p[lo + i]) * hann + c * s1 - s2
      s2 = s1
      s1 = s0
    }
    let power = s1 * s1 + s2 * s2 - c * s1 * s2
    return abs(power).squareRoot() / (Double(n) * 0.25)
  }
}

/// Sum of Goertzel powers on a frequency grid (a crude band energy).
func fxBandPower(_ x: [Float], _ range: Range<Int>, from lo: Double, to hi: Double, step: Double,
                 sampleRate: Double) -> Double {
  var total = 0.0
  var f = lo
  while f <= hi {
    let a = fxGoertzel(x, range, freq: f, sampleRate: sampleRate)
    total += a * a
    f += step
  }
  return total
}

/// Spectral centroid from a Goertzel sweep.
func fxCentroid(_ x: [Float], _ range: Range<Int>, sampleRate: Double) -> Double {
  var num = 0.0, den = 0.0
  var f = 100.0
  while f < min(12_000, sampleRate * 0.45) {
    let a = fxGoertzel(x, range, freq: f, sampleRate: sampleRate)
    num += f * a * a
    den += a * a
    f += 100
  }
  return den > 0 ? num / den : 0
}

/// Normalised correlation between x[range] and x[range + lag].
func fxCorrelation(_ x: [Float], _ range: Range<Int>, lag: Int, stride: Int = 1) -> Double {
  x.withUnsafeBufferPointer { p in
    var sxy = 0.0, sxx = 0.0, syy = 0.0
    var i = range.lowerBound
    while i < range.upperBound {
      let a = Double(p[i]), b = Double(p[i + lag])
      sxy += a * b
      sxx += a * a
      syy += b * b
      i += stride
    }
    let d = (sxx * syy).squareRoot()
    return d > 0 ? sxy / d : 0
  }
}

/// Autocorrelation peak over `lags` (coarse search on a decimated grid, then refined).
func fxAutocorrelationPeak(_ x: [Float], _ range: Range<Int>, lags: ClosedRange<Int>) -> (lag: Int, value: Double) {
  var best = (lag: lags.lowerBound, value: -2.0)
  var lag = lags.lowerBound
  while lag <= lags.upperBound {
    let v = fxCorrelation(x, range, lag: lag, stride: 4)
    if v > best.value { best = (lag, v) }
    lag += 8
  }
  let lo = max(lags.lowerBound, best.lag - 12), hi = min(lags.upperBound, best.lag + 12)
  best = (lo, -2.0)
  for l in lo...hi {
    let v = fxCorrelation(x, range, lag: l)
    if v > best.value { best = (l, v) }
  }
  return best
}

/// Counts clicks: second differences far larger than their local RMS (10 ms
/// neighbourhood), above an absolute floor. Smooth audio has second
/// differences ~ amplitude * w^2, while a step or a one-sample glitch shows up
/// at full size, so even small discontinuities stand out.
func fxClicks(_ x: [Float], _ range: Range<Int>, ratio: Double = 8, floor: Double = 1e-3,
              sampleRate: Double = 48_000) -> Int {
  let half = Int(0.005 * sampleRate)
  let lo = max(range.lowerBound, 2), hi = range.upperBound
  guard hi - lo > 2 * half + 2 else { return 0 }
  return x.withUnsafeBufferPointer { p in
    var d = [Double](repeating: 0, count: hi - lo)
    for i in lo..<hi { d[i - lo] = Double(p[i]) - 2 * Double(p[i - 1]) + Double(p[i - 2]) }
    var prefix = [Double](repeating: 0, count: d.count + 1)
    for i in 0..<d.count { prefix[i + 1] = prefix[i] + d[i] * d[i] }
    var clicks = 0
    var i = 0
    while i < d.count {
      let a = max(0, i - half), b = min(d.count, i + half + 1)
      let local = ((prefix[b] - prefix[a] - d[i] * d[i]) / Double(b - a - 1)).squareRoot()
      if abs(d[i]) > ratio * local + floor {
        clicks += 1
        i += 3  // one discontinuity spans a few second differences
        continue
      }
      i += 1
    }
    return clicks
  }
}

/// RT60 from the Schroeder energy decay curve (-5 to -25 dB, extrapolated),
/// measured on a one-pole low-passed copy (mid/low band, like a hall RT60).
func fxRT60(_ l: [Float], _ r: [Float], _ range: Range<Int>, sampleRate: Double, lowpassHz: Double = 1000) -> Double {
  let c = 1 - exp(-2 * Double.pi * lowpassHz / sampleRate)
  var sl = 0.0, sr = 0.0
  var e = [Double](repeating: 0, count: range.count)
  for (k, i) in range.enumerated() {
    sl += c * (Double(l[i]) - sl)
    sr += c * (Double(r[i]) - sr)
    e[k] = sl * sl + sr * sr
  }
  var acc = 0.0
  for k in stride(from: e.count - 1, through: 0, by: -1) {
    acc += e[k]
    e[k] = acc
  }
  let e0 = e[0]
  guard e0 > 0 else { return 0 }
  var i5 = -1, i25 = -1
  for k in 0..<e.count {
    let db = 10 * log10(e[k] / e0 + 1e-300)
    if i5 < 0, db <= -5 { i5 = k }
    if db <= -25 {
      i25 = k
      break
    }
  }
  guard i5 >= 0, i25 > i5 else { return 0 }
  return 3 * Double(i25 - i5) / sampleRate
}

/// The FX's latency (limiter look-ahead) in frames, measured with an impulse
/// through the dry chain.
func fxLatency(sampleRate: Double) -> Int {
  let h = FXHarness(sampleRate: sampleRate)
  h.dryChain()
  h.reset()
  var b = FXStereo(count: 1024)
  b.left[0] = 0.25
  b.right[0] = 0.25
  h.process(&b)
  var best = 0
  for i in 0..<b.count where abs(b.left[i]) > abs(b.left[best]) { best = i }
  return best
}
