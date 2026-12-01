import Testing
@testable import ObliqueCore

struct PalmOrientationTests {
  func facings(_ areas: [Float?]) -> [PalmFacing] {
    var orientation = PalmOrientation()
    return areas.enumerated().map { frame, area in
      orientation.update(area: area, time: Double(frame) / 30)
      return orientation.facing
    }
  }

  @Test func towardIsImmediateAndAwayTakesThreeFrames() {
    #expect(facings([0.6]) == [.toward])
    #expect(facings([0.6, -0.4, -0.4, -0.4]) == [.toward, .toward, .toward, .away])
    #expect(facings([0.6, -0.4, -0.4, 0, -0.4, -0.4, -0.4]) == [.toward, .toward, .toward, .toward, .toward, .toward, .away])
    #expect(facings([-0.4, -0.4, -0.4, 0.51]) == [.unclear, .unclear, .away, .toward])
  }

  @Test func inBetweenFramesHoldForFourHundredMilliseconds() {
    let result = facings([0.6] + Array(repeating: 0.2, count: 13))
    #expect(result[1...12].allSatisfy { $0 == .toward })
    #expect(result[13] == .unclear)
    let dropped = facings([0.6] + Array(repeating: nil, count: 13))
    #expect(dropped[12] == .toward && dropped[13] == .unclear)
    let away = facings([-0.5, -0.5, -0.5] + Array(repeating: -0.2, count: 13))
    #expect(away[3...14].allSatisfy { $0 == .away })
    #expect(away[15] == .unclear)
  }

  @Test func theTurnStartIsWhereThePalmStoppedFacingTheCamera() {
    var orientation = PalmOrientation()
    orientation.update(area: 0.6, time: 0)
    #expect(orientation.turnStartedAt == nil)
    orientation.update(area: 0.3, time: 0.1)
    orientation.update(area: -0.4, time: 0.2)
    #expect(orientation.turnStartedAt == 0.1)
    orientation.update(area: -0.4, time: 0.3)
    orientation.update(area: -0.4, time: 0.4)
    #expect(orientation.facing == .away && orientation.turnStartedAt == 0.1)
    orientation.update(area: 0.6, time: 0.5)
    #expect(orientation.turnStartedAt == nil)
  }

  @Test func theAreaIsTrustedOnlyForAPlausiblePalmWidth() {
    let right = HandMeasurement.measure(hand(.open, .right), aspect: wideAspect)
    let calibration = HandCalibration()
    #expect(PalmOrientation.area(right, side: .right, calibration: calibration)! > 0.5)
    #expect(PalmOrientation.area(right, side: .left, calibration: calibration)! < -0.5)
    let flipped = HandCalibration(palmSign: -1)
    #expect(PalmOrientation.area(right, side: .right, calibration: flipped)! < -0.5)
    let edgeOn = HandMeasurement.measure(hand(.open, .right, yaw: radians(60)), aspect: wideAspect)
    #expect(PalmOrientation.area(edgeOn, side: .right, calibration: calibration) == nil)
    let pointing = HandMeasurement.measure(hand(.open, .right, tilt: radians(60)), aspect: wideAspect)
    #expect(PalmOrientation.area(pointing, side: .right, calibration: calibration) == nil)
    #expect(PalmOrientation.area(pointing, side: .right, calibration: HandCalibration(palmWidthRatio: 1.2)) != nil)
  }

  @Test func turningAwayCapturesTheFeaturesFromBeforeTheTurn() {
    let rig = Rig()
    rig.run(20, [hand(.open, .right)])
    rig.run(40, [hand(.relaxed, .right)])
    let beforeTurn = rig.right.features
    rig.run(8) { index in [hand(.fist, .right, yaw: radians(22.5 * Float(index + 1)))] }
    rig.run(20, [hand(.fist, .right, yaw: .pi)])
    let awayAt = rig.log.firstIndex { $0[.right]!.palmFacing == .away }!
    let captured = rig.log[awayAt][.right]!.preGestureFeatures!
    #expect(abs(captured[.openness]! - beforeTurn[.openness]!) < 0.02)
    #expect(rig.right.features[.openness]! < captured[.openness]! - 0.2)
    #expect(rig.log[..<awayAt].allSatisfy { $0[.right]!.preGestureFeatures == nil })
    #expect(rig.right.preGestureFeatures == captured)
    rig.run(8) { index in [hand(.fist, .right, yaw: .pi - radians(22.5 * Float(index + 1)))] }
    #expect(rig.right.palmFacing == .toward)
    #expect(rig.right.preGestureFeatures == nil)
  }
}
