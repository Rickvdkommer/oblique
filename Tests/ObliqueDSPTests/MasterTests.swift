import Foundation
import ObliqueDSP
import Testing

/// Runs the master over whole signals, block by block, with a clock that is either stopped or
/// has the groove running from beat 0.
private final class MasterHarness {
  let master = ob_master_create()!
  let rate: Double
  let block = 256
  private var clock = ObClock()
  private var frame = 0

  init(rate: Double = 48000, running: Bool = false) {
    self.rate = rate
    ob_master_prepare(master, rate, 4096)
    ob_clock_init(&clock, 120, rate, 0)
    if running { clock.play_beat = 0 }
  }

  deinit { ob_master_destroy(master) }

  func set(_ id: Int, _ value: Float) { ob_master_set_param(master, UInt32(id), value) }

  func process(_ melodic: [Float], groove: [Float]? = nil, duck: [Float]? = nil) -> [Float] {
    var left = melodic
    var right = melodic
    let n = melodic.count
    var offset = 0
    while offset < n {
      let count = min(block, n - offset)
      clock.beat = Double(frame) * clock.beats_per_frame
      clock.frames = UInt32(count)
      let g = groove.map { Array($0[offset..<(offset + count)]) }
      let d = duck.map { Array($0[offset..<(offset + count)]) }
      left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in
          ob_master_process(master, l.baseAddress! + offset, r.baseAddress! + offset, g, g, d, UInt32(count), &clock)
        }
      }
      frame += count
      offset += count
    }
    return left
  }
}

private func sine(_ n: Int, _ hz: Double, _ amplitude: Float, rate: Double = 48000) -> [Float] {
  (0..<n).map { amplitude * Float(sin(2 * Double.pi * hz * Double($0) / rate)) }
}

private func rms(_ x: ArraySlice<Float>) -> Float {
  sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(max(x.count, 1)))
}

private func db(_ ratio: Float) -> Float { 20 * log10(ratio) }

@Suite struct MasterTests {
  @Test func parameterTableIsConsistent() {
    var identifiers = Set<String>()
    for id in 0..<ob_master_param_count() {
      var info = ObParamInfo()
      #expect(ob_master_param_info(id, &info))
      identifiers.insert(String(cString: info.identifier))
      #expect(info.def >= info.min && info.def <= info.max)
    }
    #expect(identifiers.count == Int(OB_MASTER_PARAM_COUNT))
  }

  @Test func stoppedItPassesTheMelodicBusThrough() {
    let h = MasterHarness()
    let input = sine(48000, 440, 0.3)
    let out = h.process(input)
    let latency = Int(ob_master_latency_frames(h.master))
    #expect(latency > 0 && latency < 200)
    #expect(abs(db(rms(out[24000...]) / rms(input[24000...]))) < 0.3)
    #expect(abs(out[30000 + latency] - input[30000]) < 0.01)
  }

  @Test func runningGrooveHighPassesAndTrimsThePads() {
    let low = MasterHarness(running: true)
    let lowIn = sine(96000, 60, 0.3)
    let lowOut = low.process(lowIn)
    #expect(db(rms(lowOut[72000...]) / rms(lowIn[72000...])) < -10)
    let mid = MasterHarness(running: true)
    mid.set(OB_MASTER_PAD_TRIM, -4)
    let midIn = sine(96000, 1000, 0.3)
    let midOut = mid.process(midIn)
    #expect(abs(db(rms(midOut[72000...]) / rms(midIn[72000...])) + 4) < 0.5)
    // It fades in over the first bar (2 s at 120 BPM): little change early on.
    #expect(abs(db(rms(midOut[1000..<3000]) / rms(midIn[1000..<3000]))) < 0.5)
  }

  @Test func duckGainsThePadsAndTheGrooveJoinsOnTime() {
    let h = MasterHarness()
    ob_master_set_input_latency(h.master, 72)
    let input = sine(9600, 1000, 0.2)
    let duck = [Float](repeating: 0.5, count: 9600)
    var groove = [Float](repeating: 0, count: 9600)
    groove[1000] = 0.5
    let out = h.process(input, groove: groove, duck: duck)
    #expect(abs(db(rms(out[6000...]) / rms(input[6000...])) + 6.02) < 0.3)
    let latency = Int(ob_master_latency_frames(h.master))
    let delta = out[1000 + 72 + latency] - (0.5 * input[1000 + 72])
    #expect(abs(delta - 0.5) < 0.05)
  }

  @Test func theMixFilterDarkensEverything() {
    let h = MasterHarness()
    h.set(OB_MASTER_FILTER_CUTOFF, 300)
    let groove = sine(48000, 4000, 0.3)
    let out = h.process([Float](repeating: 0, count: 48000), groove: groove)
    #expect(db(rms(out[24000...]) / rms(groove[24000...])) < -30)
  }

  @Test func theLimiterHoldsTheCeiling() {
    let h = MasterHarness()
    let out = h.process(sine(48000, 220, 2))
    #expect(out.allSatisfy { abs($0) <= 0.8913 + 1e-4 })
    #expect(ob_master_meter(h.master, UInt32(OB_MASTER_METER_LIMITER_GR)) > 6)
  }

  @Test func badInputIsSilencedAndCounted() {
    let h = MasterHarness()
    var input = sine(4096, 440, 0.3)
    input[300] = .nan
    let out = h.process(input)
    #expect(out.allSatisfy { $0.isFinite })
    #expect(ob_master_meter(h.master, UInt32(OB_MASTER_METER_SAFETY_TRIPS)) == 1)
  }
}
