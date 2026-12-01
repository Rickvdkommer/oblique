import Testing
@testable import ObliqueCore

struct OneEuroFilterTests {
  @Test func firstSamplePassesThrough() {
    var filter = OneEuroFilter()
    #expect(filter.filter(0.7, time: 3) == 0.7)
  }

  /// Jitter as heard: the RMS of frame-to-frame changes.
  func jitter(_ samples: [Float]) -> Float {
    let steps = zip(samples.dropFirst(), samples).map { $0 - $1 }
    return (steps.map { $0 * $0 }.reduce(0, +) / Float(steps.count)).squareRoot()
  }

  @Test func reducesJitterOnAStillSignalFivefold() {
    var filter = OneEuroFilter()
    var noise = Noise()
    var input: [Float] = []
    var output: [Float] = []
    for frame in 0..<300 {
      let x = 0.5 + 0.01 * noise.next()
      input.append(x)
      output.append(filter.filter(x, time: Double(frame) / 30))
    }
    #expect(jitter(Array(input.dropFirst(30))) / jitter(Array(output.dropFirst(30))) >= 5)
  }

  @Test func lagsLessThanThreeFramesOnAFastRamp() {
    var filter = OneEuroFilter()
    for frame in 0..<30 {
      _ = filter.filter(0, time: Double(frame) / 30)
    }
    let slope: Float = 2
    var lag: Float = 0
    for step in 1...15 {
      let x = slope * Float(step) / 30
      let y = filter.filter(x, time: Double(30 + step) / 30)
      lag = (x - y) / (slope / 30)
    }
    #expect(lag < 3)
  }

  @Test func usesRealTimestamps() {
    func settle(fps: Double) -> Float {
      var filter = OneEuroFilter()
      _ = filter.filter(0, time: 0)
      var y: Float = 0
      for frame in 1...Int(fps * 0.5) {
        y = filter.filter(1, time: Double(frame) / fps)
      }
      return y
    }
    #expect(abs(settle(fps: 30) - settle(fps: 60)) < 0.03)
  }

  @Test func resetForgetsTheHistory() {
    var filter = OneEuroFilter()
    for frame in 0..<30 {
      _ = filter.filter(0, time: Double(frame) / 30)
    }
    #expect(filter.filter(1, time: 1) < 0.8)
    filter.reset()
    #expect(filter.filter(1, time: 1.1) == 1)
  }

  @Test func repeatedTimestampHoldsTheValue() {
    var filter = OneEuroFilter()
    _ = filter.filter(0, time: 0)
    let y = filter.filter(1, time: 1.0 / 30)
    #expect(filter.filter(5, time: 1.0 / 30) == y)
  }
}
