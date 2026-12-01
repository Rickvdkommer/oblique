import Testing
@testable import ObliqueCore

struct PipelineTests {
  @Test func alwaysReturnsBothSides() {
    let rig = Rig()
    let readings = rig.step([])
    #expect(readings[.left]?.status == .notSeen)
    #expect(readings[.right]?.status == .notSeen)
    #expect(readings[.right]?.features.isEmpty == true)
  }

  @Test func armingTakes250Milliseconds() {
    let rig = Rig()
    rig.run(12, [hand(.open, .right)])
    let statuses = rig.log.map { $0[.right]!.status }
    #expect(statuses[0..<8].allSatisfy { $0 == .arming })
    #expect(statuses[8...].allSatisfy { $0 == .inControl })
    #expect(rig.log[7][.right]!.features.isEmpty)
    #expect(rig.log[7][.right]!.armedAt == nil)
    #expect(rig.log[8][.right]!.features[.openness] == 1)
    #expect(rig.right.armedAt == 8.0 / 30)
    #expect(rig.left.status == .notSeen)
  }

  @Test(arguments: [SyntheticHand.Fingers.fist, .indexFirst(1), .thumbFirst(1), .relaxed])
  func anyPoseArms(fingers: SyntheticHand.Fingers) {
    let rig = Rig()
    var curledTips = hand(fingers, .right)
    for (digit, tip) in [HandJoint.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip].enumerated()
    where digit > 0 && fingers.curl[digit - 1] == 1 {
      curledTips.joints[tip.rawValue].confidence = 0.25
    }
    rig.run(9, [curledTips])
    #expect(rig.right.status == .inControl)
  }

  @Test func aFistRisingIntoTheZoneArmsOnceInside() {
    let rig = Rig()
    rig.run(15) { index in [hand(.fist, .right, y: 0.05 + 0.04 * Float(index))] }
    let entered = rig.log.firstIndex { $0[.right]!.status == .arming }!
    let armed = rig.log.firstIndex { $0[.right]!.status == .inControl }!
    #expect(armed - entered == 8)
    rig.run(30, [hand(.fist, .right, y: 0.6)])
    #expect(rig.right.fingerCount == 0)
    #expect(rig.right.countCandidate == 0)
  }

  @Test func armingRestartsWhenAPalmJointIsUnsure() {
    let rig = Rig()
    var partial = hand(.open, .right)
    partial.joints[HandJoint.thumbCMC.rawValue].confidence = 0.1
    rig.run(6, [hand(.open, .right)])
    rig.step([partial])
    rig.run(8, [hand(.open, .right)])
    #expect(rig.right.status == .arming)
    rig.step([hand(.open, .right)])
    #expect(rig.right.status == .inControl)
  }

  @Test func armingNeedsHalfTheKeyJointsConfidence() {
    let rig = Rig()
    var shaky = hand(.open, .right)
    for tip in [HandJoint.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip] {
      shaky.joints[tip.rawValue].confidence = 0.05
    }
    rig.run(20, [shaky])
    #expect(rig.right.status == .arming)
  }

  @Test func zoneHasHysteresis() {
    let rig = Rig()
    let expected: [(Float, HandStatus)] = [
      (0.21, .outsideZone), (0.24, .arming), (0.19, .arming), (0.16, .outsideZone), (0.21, .outsideZone), (0.235, .arming),
    ]
    for (y, status) in expected {
      rig.step([hand(.open, .right, y: y)])
      #expect(rig.right.status == status, "palm y \(y)")
    }
  }

  @Test func displayJointsAreMirrored() {
    let rig = Rig()
    let raw = hand(.open, .left)
    rig.step([raw])
    #expect(rig.left.displayJoints.count == 21)
    for (shown, joint) in zip(rig.left.displayJoints, raw.joints) {
      #expect(shown.x == 1 - joint.x && shown.y == joint.y && shown.confidence == joint.confidence)
    }
    #expect(abs(rig.left.confidence - 0.9) < 1e-5)
    #expect(rig.right.displayJoints.isEmpty)
    rig.step([])
    #expect(rig.left.displayJoints.isEmpty)
    #expect(rig.left.confidence == 0)
  }

  @Test func featuresFollowTheSpec() {
    let rig = Rig()
    let open = SyntheticHand.make(.open, side: .right, center: [0.3, palmY(height: 0.5)], scale: 0.2, roll: 0.25)
    let relaxed = SyntheticHand.make(.relaxed, side: .right, center: [0.3, palmY(height: 0.5)], scale: 0.2, roll: 0.25)
    rig.run(10, [open])
    rig.run(60, [relaxed])
    #expect(rig.right.status == .inControl)
    let features = rig.right.features
    #expect(abs(features[.height]! - 0.5) < 1e-3)
    #expect(abs(features[.x]! - 0.7) < 1e-3)
    #expect(abs(features[.roll]! - 0.25 / (.pi / 3)) < 1e-3)
    #expect(abs(features[.openness]! - 0.49) < 0.01)
    #expect(features[.pinch]! < 0.05)
  }

  @Test func shortDropoutsAreBridged() {
    let rig = Rig()
    rig.run(10, [hand(.open, .right)])
    rig.run(20, [hand(.indexFirst(2), .right)])
    #expect(rig.right.countCandidate == 2)
    let held = rig.right.features
    let since = rig.right.candidateSince
    for _ in 0..<6 {
      rig.step([])
      #expect(rig.right.status == .inControl)
      #expect(rig.right.countCandidate == 2 && rig.right.candidateSince == since)
      #expect(rig.right.fingerCount == nil)
      #expect(rig.right.features == held)
      #expect(rig.right.palmFacing == .toward)
      #expect(rig.right.displayJoints.isEmpty)
    }
    rig.step([hand(.indexFirst(2), .right)])
    #expect(rig.right.status == .inControl)
    #expect(rig.right.countCandidate == 2 && rig.right.candidateSince == since)
  }

  @Test func longerLossHoldsTheLastValues() {
    let rig = Rig()
    rig.run(40, [hand(.open, .right, y: palmY(height: 0.7))])
    let last = rig.right.features
    rig.run(6, [])
    #expect(rig.right.status == .inControl)
    rig.step([])
    #expect(rig.right.status == .holding)
    #expect(rig.right.features == last)
    #expect(abs(rig.right.features[.height]! - 0.7) < 0.01)
    rig.run(30, [])
    #expect(rig.right.status == .holding)
    rig.step([hand(.open, .right, y: palmY(height: 0.3))])
    #expect(rig.right.status == .arming)
    #expect(rig.right.features == last)
  }

  @Test func downwardExitRestoresTheSteadyValueFromBeforeTheDrop() {
    let rig = Rig()
    let top = palmY(height: 0.7)
    rig.run(40, [hand(.open, .right, y: top)])
    rig.run(9) { index in [hand(.open, .right, y: top + (0.05 - top) * Float(index + 1) / 9)] }
    #expect(rig.right.status == .outsideZone)
    #expect(abs(rig.right.features[.height]! - 0.7) < 0.02)
    rig.run(10, [hand(.open, .right, y: 0.05)])
    #expect(abs(rig.right.features[.height]! - 0.7) < 0.02)
    rig.run(10, [])
    #expect(rig.right.status == .holding)
    #expect(abs(rig.right.features[.height]! - 0.7) < 0.02)
  }

  @Test func droppingOutOfSightMidFallAlsoRestores() {
    let rig = Rig()
    let top = palmY(height: 0.7)
    rig.run(40, [hand(.open, .right, y: top)])
    rig.run(4) { index in [hand(.open, .right, y: top - 0.07 * Float(index + 1))] }
    rig.run(10, [])
    #expect(rig.right.status == .holding)
    #expect(abs(rig.right.features[.height]! - 0.7) < 0.02)
  }

  @Test func slowLoweringKeepsWhereTheHandWent() {
    let rig = Rig()
    let top = palmY(height: 0.7)
    rig.run(40, [hand(.open, .right, y: top)])
    rig.run(90) { index in [hand(.open, .right, y: top - 0.006 * Float(index + 1))] }
    #expect(rig.right.status == .outsideZone)
    #expect(rig.right.features[.height]! < 0.1)
  }

  @Test func aQuickSecondExitIgnoresTheEarlierControlSession() {
    let rig = Rig()
    rig.run(40, [hand(.open, .right, y: palmY(height: 0.8))])
    for y: Float in [0.55, 0.35, 0.15] {
      rig.step([hand(.open, .right, y: y)])
    }
    #expect(rig.right.status == .outsideZone)
    #expect(abs(rig.right.features[.height]! - 0.8) < 0.02)
    rig.run(11) { index in [hand(.open, .right, y: 0.24 + 0.02 * Float(index))] }
    #expect(rig.right.status == .inControl)
    for y: Float in [0.3, 0.15] {
      rig.step([hand(.open, .right, y: y)])
    }
    #expect(rig.right.status == .outsideZone)
    #expect(rig.right.features[.height]! < 0.6)
  }

  @Test func topExitKeepsTheLastValues() {
    let rig = Rig()
    rig.run(30, [hand(.open, .right, y: palmY(height: 0.5))])
    rig.run(6) { index in [hand(.open, .right, y: palmY(height: 0.5 + 0.075 * Float(index + 1)))] }
    let last = rig.right.features
    #expect(last[.height]! > 0.8)
    rig.run(10, [])
    #expect(rig.right.status == .holding)
    #expect(rig.right.features == last)
  }

  @Test func lowConfidenceHoldsWithoutRearming() {
    let rig = Rig()
    rig.run(30, [hand(.open, .right, y: palmY(height: 0.5))])
    let held = rig.right.features
    rig.run(10, [hand(.fist, .right, y: palmY(height: 0.8), confidence: 0.2)])
    #expect(rig.right.status == .lowConfidence)
    #expect(rig.right.features == held)
    #expect(rig.right.fingerCount == nil)
    #expect(rig.right.armedAt == 8.0 / 30)
    rig.step([hand(.open, .right, y: palmY(height: 0.8))])
    #expect(rig.right.status == .inControl)
    #expect(rig.right.features[.height]! > held[.height]!)
  }

  @Test func leavingControlClearsTheCount() {
    let rig = Rig()
    rig.run(10, [hand(.open, .right)])
    rig.run(20, [hand(.fist, .right)])
    #expect(rig.right.countCandidate == 0)
    rig.step([hand(.fist, .right, y: 0.1)])
    #expect(rig.right.status == .outsideZone)
    #expect(rig.right.fingerCount == nil && rig.right.countCandidate == nil && rig.right.candidateSince == nil)
    #expect(rig.right.digits == FingerCounter.unknownDigits)
    #expect(rig.right.armedAt == nil)
    #expect(rig.right.palmFacing == .toward)
  }

  @Test func restoredValuesStayUntilTheHandIsBackInControl() {
    let rig = Rig()
    let top = palmY(height: 0.6)
    rig.run(40, [hand(.open, .left, y: top)])
    rig.run(3) { index in [hand(.open, .left, y: top - 0.2 * Float(index + 1))] }
    #expect(rig.left.status == .outsideZone)
    let restored = rig.left.features
    #expect(abs(restored[.height]! - 0.6) < 0.02)
    rig.run(5, [hand(.open, .left, y: palmY(height: 0.3))])
    #expect(rig.left.status == .arming)
    #expect(rig.left.features == restored)
    rig.run(30, [hand(.open, .left, y: palmY(height: 0.3))])
    #expect(rig.left.status == .inControl)
    #expect(abs(rig.left.features[.height]! - 0.3) < 0.01)
  }

  @Test func aHandThatJumpsBeyondContinuityMustRearm() {
    let rig = Rig()
    rig.run(10, [hand(.open, .right)])
    rig.run(20, [hand(.fist, .right)])
    #expect(rig.right.countCandidate == 0)
    rig.step([hand(.fist, .right, x: 0.02)])
    #expect(rig.right.status == .arming)
    #expect(rig.right.countCandidate == nil)
    rig.run(7, [hand(.fist, .right, x: 0.02)])
    #expect(rig.right.status == .arming)
    rig.step([hand(.fist, .right, x: 0.02)])
    #expect(rig.right.status == .inControl)
  }

  @Test func settingsChangesApplyToTheNextFrame() {
    let rig = Rig()
    rig.step([hand(.open, .right, y: 0.3)])
    #expect(rig.right.status == .arming)
    rig.pipeline.settings.zoneLine = 0.5
    rig.step([hand(.open, .right, y: 0.3)])
    #expect(rig.right.status == .outsideZone)
  }

  @Test func resetForgetsEverything() {
    let rig = Rig()
    rig.run(20, [hand(.open, .right)])
    rig.pipeline.reset()
    rig.step([])
    #expect(rig.right.status == .notSeen)
    #expect(rig.right.features.isEmpty)
  }
}
