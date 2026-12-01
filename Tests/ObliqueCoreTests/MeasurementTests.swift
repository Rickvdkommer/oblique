import Foundation
import Testing
@testable import ObliqueCore

struct MeasurementTests {
  func measure(
    _ fingers: SyntheticHand.Fingers,
    side: HandSide = .right,
    scale: Float = 0.25,
    roll: Float = 0,
    yaw: Float = 0,
    tilt: Float = 0,
    aspect: Float = wideAspect
  ) -> HandMeasurement {
    let hand = SyntheticHand.make(
      fingers, side: side, center: [0.4, 0.5], scale: scale, roll: roll, yaw: yaw, tilt: tilt, aspect: aspect)
    return HandMeasurement.measure(hand, aspect: aspect)
  }

  func openness(_ measurement: HandMeasurement) -> Float {
    HandMeasurement.openness(extensionRatio: measurement.extensionRatio, calibration: HandCalibration())
  }

  @Test(arguments: HandSide.allCases)
  func extensionRatiosAreInTheTypicalRanges(side: HandSide) {
    #expect((1.8...2.1).contains(measure(.open, side: side).extensionRatio))
    #expect((1.45...1.5).contains(measure(.relaxed, side: side).extensionRatio))
    #expect((0.9...1.0).contains(measure(.fist, side: side).extensionRatio))
  }

  @Test func opennessSpansFistToOpen() {
    #expect(openness(measure(.open)) == 1)
    #expect(abs(openness(measure(.relaxed)) - 0.5) < 0.03)
    #expect(openness(measure(.fist)) == 0)
    #expect(HandMeasurement.openness(extensionRatio: 1.475, calibration: HandCalibration()) == 0.5)
  }

  @Test func anOpenHandDoesNotPinch() {
    #expect(measure(.open).pinchRatio > 0.6)
  }

  @Test func scaleInvariant() {
    let small = measure(.relaxed, scale: 0.15)
    let large = measure(.relaxed, scale: 0.35)
    for (a, b) in zip(small.fingerExtensions + small.tipReach, large.fingerExtensions + large.tipReach) {
      #expect(abs(a - b) < 1e-4)
    }
    #expect(abs(small.pinchRatio - large.pinchRatio) < 1e-4)
    #expect(abs(small.thumb.clearance - large.thumb.clearance) < 1e-4)
    #expect(abs(small.signedPalmArea - large.signedPalmArea) < 1e-4)
    #expect(abs(large.handScale / small.handScale - 0.35 / 0.15) < 1e-3)
    #expect(abs(small.handScale - 0.15) < 1e-4)
  }

  @Test(arguments: [-30, 30] as [Float])
  func rollRobust(degrees: Float) {
    let upright = measure(.relaxed)
    let tilted = measure(.relaxed, roll: radians(degrees))
    #expect(abs(upright.extensionRatio - tilted.extensionRatio) < 1e-4)
    #expect(abs(upright.pinchRatio - tilted.pinchRatio) < 1e-4)
    #expect(abs(upright.handScale - tilted.handScale) < 1e-4)
    #expect(abs(upright.signedPalmArea - tilted.signedPalmArea) < 1e-4)
    #expect(abs(upright.palmWidthRatio - tilted.palmWidthRatio) < 1e-4)
    #expect(abs(upright.thumb.spread - tilted.thumb.spread) < 1e-4)
    #expect(abs(upright.thumb.bend - tilted.thumb.bend) < 1e-2)
    #expect(abs(tilted.roll - degrees / 60) < 1e-3)
  }

  @Test func rollIsPositiveWhenLeaningRightInTheMirroredView() {
    let hand = SyntheticHand.make(.open, side: .left, center: [0.6, 0.5], scale: 0.25, roll: 0.3)
    let mirroredLean = (1 - hand[.middleMCP].x) - (1 - hand[.wrist].x)
    #expect(mirroredLean > 0)
    #expect(HandMeasurement.measure(hand, aspect: wideAspect).roll > 0)
    #expect(abs(measure(.open, roll: 1.5).roll - 1) < 1e-6)
  }

  @Test func aspectCorrected() {
    let wide = measure(.relaxed, roll: 0.4)
    let classic = measure(.relaxed, roll: 0.4, aspect: 4.0 / 3.0)
    #expect(abs(wide.extensionRatio - classic.extensionRatio) < 1e-4)
    #expect(abs(wide.handScale - classic.handScale) < 1e-4)
    #expect(abs(wide.roll - classic.roll) < 1e-4)
    #expect(abs(wide.signedPalmArea - classic.signedPalmArea) < 1e-4)
    let hand = SyntheticHand.make(.relaxed, side: .right, center: [0.4, 0.5], scale: 0.25, roll: 0.4)
    let ignoringAspect = HandMeasurement.measure(hand, aspect: 1)
    #expect(abs(ignoringAspect.roll - wide.roll) > 0.1)
  }

  @Test func palmCentreStaysInUnmirroredImageCoordinates() {
    let hand = SyntheticHand.make(.fist, side: .right, center: [0.3, 0.6], scale: 0.2, roll: 0.2)
    let palm = HandMeasurement.measure(hand, aspect: wideAspect).palmCenter
    #expect(abs(palm.x - 0.3) < 1e-5)
    #expect(abs(palm.y - 0.6) < 1e-5)
  }

  @Test func confidences() {
    var hand = SyntheticHand.make(.open, side: .right, center: [0.3, 0.5], scale: 0.2, confidence: 0.8)
    #expect(abs(HandMeasurement.measure(hand, aspect: wideAspect).keyConfidence - 0.8) < 1e-5)
    hand.joints[HandJoint.thumbCMC.rawValue].confidence = 0.2
    hand.joints[HandJoint.ringPIP.rawValue].confidence = 0.1
    hand.joints[HandJoint.thumbIP.rawValue].confidence = 0.4
    let partial = HandMeasurement.measure(hand, aspect: wideAspect)
    #expect(abs(partial.keyConfidence - 0.8) < 1e-5)
    #expect(partial.palmConfidence == 0.2)
    #expect(partial.digitConfidence == [0.4, 0.8, 0.8, 0.1, 0.8])
  }

  @Test func syntheticHandsFaceTheCameraWithThumbsTowardTheCentre() {
    let right = SyntheticHand.make(.open, side: .right, center: [0.3, 0.5], scale: 0.2)
    let left = SyntheticHand.make(.open, side: .left, center: [0.7, 0.5], scale: 0.2)
    #expect(right.chirality == .right && left.chirality == .left)
    #expect(right[.thumbTip].x > right[.littleTip].x)
    #expect(left[.thumbTip].x < left[.littleTip].x)
    #expect(right[.middleTip].y > right[.wrist].y)
  }

  @Test func aRightPalmTowardTheCameraHasAPositiveArea() {
    let right = measure(.open, side: .right)
    let left = measure(.open, side: .left)
    #expect(right.signedPalmArea > 0.55)
    #expect(abs(left.signedPalmArea + right.signedPalmArea) < 1e-4)
    #expect(abs(measure(.open, side: .right, yaw: .pi).signedPalmArea + right.signedPalmArea) < 1e-4)
    #expect(abs(measure(.fist, side: .right).signedPalmArea - right.signedPalmArea) < 1e-4)
  }

  @Test func turningNarrowsThePalmAndTiltingWidensIt() {
    let front = measure(.open)
    #expect((0.65...0.7).contains(front.palmWidthRatio))
    let turned = measure(.open, yaw: radians(60))
    #expect(abs(turned.palmWidthRatio - front.palmWidthRatio * 0.5) < 0.02)
    #expect(abs(turned.signedPalmArea - front.signedPalmArea * 0.5) < 1e-3)
    let tilted = measure(.open, tilt: radians(50))
    #expect(abs(tilted.palmWidthRatio - front.palmWidthRatio / cos(radians(50))) < 0.01)
  }

  @Test func tipsReachPastThePIPOnlyWhenStraight() {
    #expect(measure(.open).tipReach.allSatisfy { $0 > 0.2 })
    #expect(measure(.fist).tipReach.allSatisfy { $0 < 0 })
  }

  @Test func thumbShapes() {
    let open = measure(.open).thumb
    #expect(open.bend < 20 && open.spread > 0.6 && open.clearance > 0.5)
    let fist = measure(.fist).thumb
    #expect(fist.bend > 80 && fist.spread < 0)
    let adducted = measure(SyntheticHand.Fingers(curl: [0, 0, 0, 0], thumb: .adducted)).thumb
    #expect(adducted.clearance < 0.25)
    let relaxed = measure(.relaxed).thumb
    #expect((0.2...0.45).contains(relaxed.spread) && (0.3...0.4).contains(relaxed.clearance))
  }

  @Test(arguments: [SyntheticHand.Fingers.open, .fist, .thumbFirst(2), .indexFirst(4)])
  func mirrorAndBackViewsMeasureAlike(fingers: SyntheticHand.Fingers) {
    let front = measure(fingers, side: .right)
    for other in [measure(fingers, side: .left), measure(fingers, side: .right, yaw: .pi)] {
      for (a, b) in zip(front.fingerExtensions + front.tipReach, other.fingerExtensions + other.tipReach) {
        #expect(abs(a - b) < 1e-4)
      }
      #expect(abs(front.thumb.spread - other.thumb.spread) < 1e-4)
      #expect(abs(front.thumb.bend - other.thumb.bend) < 1e-2)
      #expect(abs(front.thumb.clearance - other.thumb.clearance) < 1e-4)
      #expect(abs(front.palmWidthRatio - other.palmWidthRatio) < 1e-4)
    }
  }

  @Test func farSideJointsLoseConfidenceWhenEdgeOn() {
    let edgeOn = SyntheticHand.make(.open, side: .right, center: [0.3, 0.5], scale: 0.2, yaw: .pi / 2)
    #expect(abs(edgeOn[.littleMCP].confidence - 0.18) < 1e-5)
    #expect(edgeOn[.indexMCP].confidence == 0.9)
    let back = SyntheticHand.make(.fist, side: .right, center: [0.3, 0.5], scale: 0.2, yaw: .pi)
    #expect(back.joints.allSatisfy { abs($0.confidence - 0.9) < 1e-5 })
  }

  @Test func chiralityCanBeOverridden() {
    #expect(SyntheticHand.make(.open, side: .right, center: [0.3, 0.5], scale: 0.2, chirality: .left).chirality == .left)
  }
}
