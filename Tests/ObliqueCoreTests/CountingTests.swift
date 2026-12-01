import Foundation
import Testing
@testable import ObliqueCore

struct CountingTests {
  typealias Fingers = SyntheticHand.Fingers

  static let styles: [(name: String, shape: @Sendable (Int) -> Fingers)] = [
    ("thumb-first", Fingers.thumbFirst), ("index-first", Fingers.indexFirst),
  ]

  func describe(_ raw: RawHand) -> String {
    let m = HandMeasurement.measure(raw, aspect: wideAspect)
    let levels = m.fingerExtensions.map { String(format: "%.2f", ($0 - 0.95) / 0.95) }.joined(separator: " ")
    let reach = m.tipReach.map { String(format: "%.2f", $0) }.joined(separator: " ")
    return String(
      format: "levels [%@] reach [%@] thumb bend %.0f spread %.2f clearance %.2f area %.2f width %.2f",
      levels, reach, m.thumb.bend, m.thumb.spread, m.thumb.clearance, m.signedPalmArea, m.palmWidthRatio)
  }

  @Test(arguments: HandSide.allCases, [0.12, 0.25] as [Float])
  func countsEitherWayAtAnyAngle(side: HandSide, scale: Float) {
    for style in Self.styles {
      for count in 0...5 {
        for roll: Float in [-30, 0, 30] {
          for yaw: Float in [-30, 0, 30] {
            let raw = hand(style.shape(count), side, scale: scale, roll: radians(roll), yaw: radians(yaw))
            let rig = Rig()
            rig.run(16, [raw])
            let reading = rig.last[side]!
            #expect(
              reading.fingerCount == count && reading.countCandidate == count,
              "\(style.name) \(count) roll \(roll) yaw \(yaw): \(reading.digits.map(\.rawValue)) \(describe(raw))")
          }
        }
      }
    }
  }

  @Test(arguments: HandSide.allCases)
  func fourWithTheThumbAgainstTheIndexIsFour(side: HandSide) {
    let shape = Fingers(curl: [0, 0, 0, 0], thumb: .adducted)
    for roll: Float in [-30, 0, 30] {
      for yaw: Float in [-30, 0, 30] {
        let rig = Rig()
        rig.run(16, [hand(shape, side, roll: radians(roll), yaw: radians(yaw))])
        #expect(rig.last[side]!.countCandidate == 4, "roll \(roll) yaw \(yaw)")
      }
    }
  }

  @Test(arguments: [-30, 0, 30] as [Float])
  func aRelaxedHandNeverCounts(yaw: Float) {
    let rig = Rig()
    rig.run(90, [hand(.relaxed, .left, yaw: radians(yaw))])
    #expect(rig.left.status == .inControl)
    #expect(rig.log.allSatisfy { $0[.left]!.fingerCount == nil && $0[.left]!.countCandidate == nil })
  }

  @Test func fingersTiltedTowardTheCameraHoldTheCount() {
    let neutral = HandMeasurement.measure(hand(.open, .left), aspect: wideAspect).palmWidthRatio
    var settings = HandSettings()
    settings.calibration[.left]?.palmWidthRatio = neutral
    let rig = Rig(settings: settings)
    rig.run(30, [hand(.indexFirst(3), .left)])
    #expect(rig.left.countCandidate == 3)
    rig.run(10) { index in [hand(.indexFirst(3), .left, tilt: radians(5 * Float(index + 1)))] }
    rig.run(45, [hand(.indexFirst(3), .left, tilt: radians(50))])
    #expect(rig.left.palmFacing == .unclear)
    #expect(rig.left.fingerCount == nil)
    #expect(rig.log.allSatisfy { [nil, 3].contains($0[.left]!.countCandidate) })
    #expect(rig.log.allSatisfy { [nil, 3].contains($0[.left]!.fingerCount) })
  }

  @Test(arguments: HandSide.allCases, [-60, 60] as [Float])
  func aFistYawedSixtyDegreesIsNeverAway(side: HandSide, degrees: Float) {
    let rig = Rig()
    rig.run(15, [hand(.fist, side)])
    rig.run(15) { index in [hand(.fist, side, yaw: radians(degrees * Float(index + 1) / 15))] }
    rig.run(30, [hand(.fist, side, yaw: radians(degrees))])
    #expect(rig.log.allSatisfy { $0[side]!.palmFacing != .away })
    #expect(rig.last[side]!.palmFacing == .unclear)
  }

  @Test(arguments: [false, true])
  func aFullTurnThroughADropoutIsOneAwayEpisodeOnTheSameHand(withLeftHand: Bool) {
    let rig = Rig()
    let left = withLeftHand ? [hand(.open, .left)] : []
    func right(_ degrees: Float) -> RawHand {
      hand(.thumbFirst(3), .right, yaw: radians(degrees), chirality: abs(degrees) > 90 ? .left : .right)
    }
    rig.run(20, left + [right(0)])
    rig.run(15) { index in (6...9).contains(index) ? left : left + [right(180 * Float(index) / 14)] }
    rig.run(60, left + [right(180)])
    rig.run(15) { index in left + [right(180 - 180 * Float(index) / 14)] }
    rig.run(30, left + [right(0)])

    let facings = rig.log.map { $0[.right]!.palmFacing }
    let episodes = zip(facings, [PalmFacing.unclear] + facings).count { $0 == .away && $1 != .away }
    #expect(episodes == 1)
    #expect(facings.last == .toward)
    let armed = rig.log.firstIndex { $0[.right]!.status == .inControl }!
    #expect(rig.log[armed...].allSatisfy { $0[.right]!.status.isInControl })
    #expect(rig.log.allSatisfy { $0[.left]!.status == (withLeftHand ? $0[.left]!.status : .notSeen) })
    #expect(rig.log.allSatisfy { $0[.left]!.displayJoints.allSatisfy { $0.x < 0.5 } })
    #expect(rig.log.allSatisfy { $0[.right]!.displayJoints.allSatisfy { $0.x > 0.5 } })
  }

  @Test(arguments: [false, true])
  func fingersRisingOneByOneNeverSettleOnTheCountsBetween(thumbFirst: Bool) {
    let rig = Rig()
    let start = thumbFirst ? Fingers.thumbFirst(1) : .indexFirst(1)
    let end = thumbFirst ? Fingers.thumbFirst(4) : .indexFirst(4)
    let rising = thumbFirst ? [0, 1, 2] : [1, 2, 3]
    rig.run(40, [hand(start, .left)])
    #expect(rig.left.countCandidate == 1)
    rig.run(20) { frame in
      var shape = start
      for (order, finger) in rising.enumerated() {
        let progress = (Float(frame) / 30 - 0.08 * Float(order)) / 0.1
        shape.curl[finger] = 1 + (end.curl[finger] - 1) * progress.clamped()
      }
      return [hand(shape, .left)]
    }
    rig.run(20, [hand(end, .left)])
    #expect(rig.left.countCandidate == 4)
    #expect(rig.log.allSatisfy { ![2, 3].contains($0[.left]!.countCandidate) })
  }

  @Test func curledFingertipsThatFadeBelowTheFloorKeepCounting() {
    let rig = Rig()
    func fading(_ fingers: Fingers, tipConfidence: Float) -> RawHand {
      var raw = hand(fingers, .left)
      for (index, tip) in [HandJoint.indexTip, .middleTip, .ringTip, .littleTip].enumerated() where fingers.curl[index] == 1 {
        raw.joints[tip.rawValue].confidence = tipConfidence
      }
      return raw
    }
    rig.run(20, [hand(.open, .left)])
    rig.run(20, [fading(.indexFirst(1), tipConfidence: 0.9)])
    rig.run(40, [fading(.indexFirst(1), tipConfidence: 0.2)])
    #expect(rig.left.fingerCount == 1 && rig.left.countCandidate == 1)
    rig.run(20, [fading(.fist, tipConfidence: 0.9)])
    rig.run(40, [fading(.fist, tipConfidence: 0.2)])
    #expect(rig.left.fingerCount == 0 && rig.left.countCandidate == 0)
  }
}
