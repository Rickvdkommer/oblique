import Testing
@testable import ObliqueCore

struct FingerCounterTests {
  static let open = ThumbShape(spread: 0.8, bend: 10, clearance: 0.6)
  static let tucked = ThumbShape(spread: -0.2, bend: 90, clearance: 0.1)

  /// A measurement with finger levels (0 = default fist, 1 = default open) and a thumb shape.
  func measurement(
    _ levels: [Float],
    thumb: ThumbShape = FingerCounterTests.open,
    reach: [Float] = [0.3, 0.3, 0.3, 0.3],
    width: Float = 0.8,
    confidence: [Float] = [0.9, 0.9, 0.9, 0.9, 0.9]
  ) -> HandMeasurement {
    HandMeasurement(
      fingerExtensions: levels.map { 0.95 + $0 * 0.95 },
      tipReach: reach,
      extensionRatio: 1.5,
      thumb: thumb,
      signedPalmArea: 0.6,
      palmWidthRatio: width,
      handScale: 0.2,
      pinchRatio: 1,
      palmCenter: [0.3, 0.5],
      roll: 0,
      keyConfidence: 0.9,
      palmConfidence: 0.9,
      digitConfidence: confidence
    )
  }

  struct Feed {
    var counter = FingerCounter()
    var frame = 0
    var calibration = HandCalibration()

    mutating func step(_ measurement: HandMeasurement, facing: PalmFacing = .toward, speed: Float = 0) {
      counter.update(measurement, facing: facing, palmSpeed: speed, calibration: calibration, time: Double(frame) / 30)
      frame += 1
    }

    mutating func skip() {
      counter.skip(time: Double(frame) / 30)
      frame += 1
    }

    var time: Double { Double(frame - 1) / 30 }
  }

  @Test func digitsSwitchWithHysteresis() {
    var feed = Feed()
    feed.step(measurement([0.5, 0.5, 0.5, 0.5]))
    #expect(feed.counter.digits == [.extended, .unknown, .unknown, .unknown, .unknown])
    #expect(feed.counter.count == nil)
    feed.step(measurement([0.61, 0.34, 0.7, 0.2]))
    #expect(feed.counter.digits == [.extended, .extended, .curled, .extended, .curled])
    #expect(feed.counter.count == 3)
    feed.step(measurement([0.36, 0.59, 0.36, 0.59]))
    #expect(feed.counter.digits == [.extended, .extended, .curled, .extended, .curled])
    feed.step(measurement([0.34, 0.61, 0.34, 0.61]))
    #expect(feed.counter.digits == [.extended, .curled, .extended, .curled, .extended])
  }

  @Test func calibratedFingersSetTheirOwnLevels() {
    var feed = Feed()
    feed.calibration.fingerFist = [1.2, 0.95, 0.95, 0.95]
    feed.calibration.fingerOpen = [1.6, 1.9, 1.9, 1.9]
    let ratio: Float = 1.5
    feed.step(measurement([(ratio - 0.95) / 0.95, 1, 1, 1]))
    #expect(feed.counter.digits[1] == .extended)
    feed.calibration.fingerOpen = [1.25, 1.9, 1.9, 1.9]
    feed.counter.reset()
    feed.step(measurement([(1.3 - 0.95) / 0.95, 1, 1, 1]))
    #expect(feed.counter.digits[1] == .unknown)
  }

  @Test func theRingFingerNeedsLessWhenTheLittleFingerIsFolded() {
    var feed = Feed()
    feed.step(measurement([1, 1, 0.5, 0]))
    #expect(feed.counter.digits == [.extended, .extended, .extended, .extended, .curled])
    feed.counter.reset()
    feed.step(measurement([1, 1, 0.5, 1]))
    #expect(feed.counter.digits[3] == .unknown)
    feed.counter.reset()
    feed.step(measurement([1, 0.2, 0.5, 0]))
    #expect(feed.counter.digits[3] == .unknown)
  }

  @Test func aTipThatDoesNotReachPastItsPIPCannotBeExtended() {
    var feed = Feed()
    feed.step(measurement([1, 1, 1, 1], reach: [0.3, -0.05, 0.3, 0.3]))
    #expect(feed.counter.digits[2] == .unknown)
    feed.step(measurement([1, 0, 1, 1]))
    feed.step(measurement([1, 1, 1, 1], reach: [0.3, -0.05, 0.3, 0.3]))
    #expect(feed.counter.digits[2] == .curled)
    feed.step(measurement([1, 1, 1, 1]))
    feed.step(measurement([1, 1, 1, 1], reach: [0.3, -0.05, 0.3, 0.3]))
    #expect(feed.counter.digits[2] == .unknown)
    #expect(feed.counter.count == nil)
  }

  @Test func unsureJointsKeepTheirState() {
    var feed = Feed()
    feed.step(measurement([1, 1, 0, 0]))
    #expect(feed.counter.count == 3)
    feed.step(measurement([0, 0, 1, 1], confidence: [0.2, 0.9, 0.2, 0.9, 0.2]))
    #expect(feed.counter.digits == [.extended, .curled, .extended, .extended, .curled])
    #expect(feed.counter.count == 3)
    feed.counter.reset()
    feed.step(measurement([1, 1, 0, 0], confidence: [0.9, 0.9, 0.2, 0.9, 0.9]))
    #expect(feed.counter.digits == [.extended, .extended, .unknown, .curled, .curled])
    #expect(feed.counter.count == nil)
  }

  @Test func thumbThresholds() {
    var feed = Feed()
    for (shape, expected) in [
      (ThumbShape(spread: 0.46, bend: 34, clearance: 0.41), DigitState.extended),
      (ThumbShape(spread: 0.3, bend: 34, clearance: 0.41), .extended),
      (ThumbShape(spread: 0.19, bend: 34, clearance: 0.41), .curled),
      (ThumbShape(spread: 0.46, bend: 45, clearance: 0.41), .curled),
      (ThumbShape(spread: 0.46, bend: 34, clearance: 0.41), .extended),
      (ThumbShape(spread: 0.46, bend: 56, clearance: 0.41), .curled),
      (ThumbShape(spread: 0.46, bend: 34, clearance: 0.35), .curled),
      (ThumbShape(spread: 0.46, bend: 34, clearance: 0.29), .curled),
    ] {
      feed.step(measurement([0, 0, 0, 0], thumb: shape))
      #expect(feed.counter.digits[0] == expected, "\(shape)")
    }
  }

  @Test func aTurnedPalmIgnoresTheThumbsSpread() {
    var feed = Feed()
    feed.calibration.palmWidthRatio = 0.85
    let hidden = ThumbShape(spread: 0.1, bend: 20, clearance: 0.5)
    feed.step(measurement([0, 0, 0, 0], thumb: hidden, width: 0.8))
    #expect(feed.counter.digits[0] == .curled)
    feed.step(measurement([0, 0, 0, 0], thumb: hidden, width: 0.5))
    #expect(feed.counter.digits[0] == .extended)
  }

  @Test func calibratedThumbShapesMoveTheThresholds() {
    var feed = Feed()
    feed.calibration.thumbFist = ThumbShape(spread: 0.2, bend: 60, clearance: 0.3)
    feed.calibration.thumbOpen = ThumbShape(spread: 1.2, bend: 10, clearance: 0.7)
    feed.step(measurement([0, 0, 0, 0], thumb: ThumbShape(spread: 0.5, bend: 20, clearance: 0.6)))
    #expect(feed.counter.digits[0] == .curled)
    feed.step(measurement([0, 0, 0, 0], thumb: ThumbShape(spread: 0.85, bend: 20, clearance: 0.6)))
    #expect(feed.counter.digits[0] == .extended)
    feed.calibration.thumbOpen = ThumbShape(spread: 0.3, bend: 50, clearance: 0.35)
    feed.counter.reset()
    feed.step(measurement([0, 0, 0, 0], thumb: ThumbShape(spread: 0.46, bend: 34, clearance: 0.41)))
    #expect(feed.counter.digits[0] == .extended)
  }

  @Test func aFrameCountsOnlyWhenSteadyFacingAndConfident() {
    var feed = Feed()
    feed.step(measurement([1, 1, 0, 0]))
    #expect(feed.counter.count == 3)
    feed.step(measurement([1, 1, 0, 0]), speed: 0.6)
    #expect(feed.counter.count == nil)
    feed.step(measurement([1, 1, 0, 0]), facing: .unclear)
    #expect(feed.counter.count == nil)
    feed.step(measurement([1, 1, 0, 0]), facing: .away)
    #expect(feed.counter.count == 3)
    var shaky = measurement([1, 1, 0, 0])
    shaky.keyConfidence = 0.45
    feed.step(shaky)
    #expect(feed.counter.count == nil)
    shaky = measurement([1, 1, 0, 0])
    shaky.palmConfidence = 0.25
    feed.step(shaky)
    #expect(feed.counter.count == nil)
  }

  @Test func theCandidateNeedsTheLastThreeFramesAndEightyPercent() {
    var feed = Feed()
    let two = measurement([1, 1, 0, 0], thumb: Self.tucked)
    let three = measurement([1, 1, 1, 0], thumb: Self.tucked)
    feed.step(two)
    feed.step(two)
    #expect(feed.counter.candidate == nil)
    feed.step(two)
    #expect(feed.counter.candidate == 2)
    let since = feed.time
    #expect(feed.counter.candidateSince == since)
    for _ in 0..<12 {
      feed.step(two)
    }
    feed.step(three)
    #expect(feed.counter.candidate == nil && feed.counter.candidateSince == nil)
    feed.step(two)
    feed.step(two)
    #expect(feed.counter.candidate == nil)
    feed.step(two)
    #expect(feed.counter.candidate == 2)
    #expect(feed.counter.candidateSince == feed.time)
    for index in 0..<12 {
      feed.step(three)
      #expect(feed.counter.candidate == (index >= 9 ? 3 : nil), "frame \(index)")
    }
  }

  @Test func shortInvalidStretchesKeepTheCandidate() {
    var feed = Feed()
    let two = measurement([1, 1, 0, 0], thumb: Self.tucked)
    for _ in 0..<10 {
      feed.step(two)
    }
    let since = feed.counter.candidateSince
    for _ in 0..<11 {
      feed.skip()
      #expect(feed.counter.candidate == 2 && feed.counter.candidateSince == since)
    }
    feed.step(two, speed: 1)
    #expect(feed.counter.candidate == 2)
    feed.step(two)
    #expect(feed.counter.candidate == 2 && feed.counter.candidateSince == since)
    for _ in 0..<13 {
      feed.skip()
    }
    #expect(feed.counter.candidate == nil && feed.counter.candidateSince == nil)
  }
}
