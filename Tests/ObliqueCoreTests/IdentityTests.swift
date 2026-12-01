import Testing
@testable import ObliqueCore

struct IdentityTests {
  func assign(
    _ identity: inout HandIdentity,
    _ hands: [RawHand],
    frame: Int,
    invert: Bool = false
  ) -> [HandSide: Int] {
    let measurements = hands.map { HandMeasurement.measure($0, aspect: wideAspect) }
    return identity.assign(hands, measurements: measurements, time: Double(frame) / 30, invertChirality: invert)
      .mapValues(\.index)
  }

  /// A hand at a mirrored-view position, optionally with a wrong or missing chirality.
  func hand(
    mirroredX: Float,
    y: Float = 0.5,
    side: HandSide = .right,
    chirality: Chirality? = nil,
    scale: Float = 0.2
  ) -> RawHand {
    var hand = SyntheticHand.make(.open, side: side, center: [1 - mirroredX, y], scale: scale)
    if let chirality {
      hand.chirality = chirality
    }
    return hand
  }

  @Test func assignsNewHandsByMirroredScreenSide() {
    var identity = HandIdentity()
    let left = hand(mirroredX: 0.3, side: .left, chirality: .unknown)
    let right = hand(mirroredX: 0.7, side: .right, chirality: .unknown)
    #expect(assign(&identity, [left, right], frame: 0) == [.left: 0, .right: 1])
  }

  @Test func bandIsResolvedByChirality() {
    var identity = HandIdentity()
    #expect(assign(&identity, [hand(mirroredX: 0.52, chirality: .left)], frame: 0) == [.left: 0])
    var other = HandIdentity()
    #expect(assign(&other, [hand(mirroredX: 0.48, chirality: .right)], frame: 0) == [.right: 0])
  }

  @Test func bandWithoutChiralityKeepsThePreviousSide() {
    var identity = HandIdentity()
    _ = assign(&identity, [hand(mirroredX: 0.4, chirality: .unknown)], frame: 0)
    #expect(assign(&identity, [hand(mirroredX: 0.53, y: 0.9, chirality: .unknown)], frame: 30) == [.left: 0])
  }

  @Test func continuitySurvivesHandsCrossingSlightly() {
    var identity = HandIdentity()
    for frame in 0...12 {
      let shift = Float(frame) * 0.015
      let right = hand(mirroredX: 0.62 - shift, y: 0.6, side: .right)
      let left = hand(mirroredX: 0.38 + shift, y: 0.4, side: .left)
      #expect(assign(&identity, [left, right], frame: frame) == [.left: 0, .right: 1])
    }
  }

  @Test func continuityReportsNewAndContinuedHands() {
    var identity = HandIdentity()
    let measurements = [HandMeasurement.measure(hand(mirroredX: 0.7), aspect: wideAspect)]
    let first = identity.assign([hand(mirroredX: 0.7)], measurements: measurements, time: 0, invertChirality: false)
    let second = identity.assign([hand(mirroredX: 0.7)], measurements: measurements, time: 1.0 / 30, invertChirality: false)
    let afterLoss = identity.assign([hand(mirroredX: 0.7)], measurements: measurements, time: 2, invertChirality: false)
    #expect(first[.right] == HandIdentity.Match(index: 0, continued: false))
    #expect(second[.right] == HandIdentity.Match(index: 0, continued: true))
    #expect(afterLoss[.right] == HandIdentity.Match(index: 0, continued: false))
  }

  @Test func chiralityVoteFlipsOnlyAtTwelveOfFifteen() {
    var identity = HandIdentity()
    for frame in 0..<11 {
      #expect(assign(&identity, [hand(mirroredX: 0.7, chirality: .left)], frame: frame) == [.right: 0])
    }
    #expect(assign(&identity, [hand(mirroredX: 0.7, chirality: .left)], frame: 11) == [.left: 0])
    #expect(assign(&identity, [hand(mirroredX: 0.7, chirality: .left)], frame: 12) == [.left: 0])
  }

  @Test func elevenOfFifteenNeverFlips() {
    var identity = HandIdentity()
    for frame in 0..<90 {
      let chirality: Chirality = frame % 15 < 11 ? .left : .right
      #expect(assign(&identity, [hand(mirroredX: 0.7, chirality: chirality)], frame: frame) == [.right: 0])
    }
  }

  @Test func unknownChiralityDoesNotVote() {
    var identity = HandIdentity()
    for frame in 0..<11 {
      _ = assign(&identity, [hand(mirroredX: 0.7, chirality: .left)], frame: frame)
    }
    for frame in 11..<40 {
      #expect(assign(&identity, [hand(mirroredX: 0.7, chirality: .unknown)], frame: frame) == [.right: 0])
    }
  }

  @Test func invertChiralityFlipsTheVotes() {
    var agreeing = HandIdentity()
    for frame in 0..<30 {
      #expect(assign(&agreeing, [hand(mirroredX: 0.7, chirality: .left)], frame: frame, invert: true) == [.right: 0])
    }
    var disagreeing = HandIdentity()
    for frame in 0..<11 {
      _ = assign(&disagreeing, [hand(mirroredX: 0.7, chirality: .right)], frame: frame, invert: true)
    }
    #expect(assign(&disagreeing, [hand(mirroredX: 0.7, chirality: .right)], frame: 11, invert: true) == [.left: 0])
  }

  @Test func consistentlyWrongChiralitySwapsBothHands() {
    var identity = HandIdentity()
    let left = hand(mirroredX: 0.3, side: .left, chirality: .right)
    let right = hand(mirroredX: 0.7, side: .right, chirality: .left)
    for frame in 0..<11 {
      #expect(assign(&identity, [left, right], frame: frame) == [.left: 0, .right: 1])
    }
    #expect(assign(&identity, [left, right], frame: 11) == [.left: 1, .right: 0])
    #expect(assign(&identity, [left, right], frame: 12) == [.left: 1, .right: 0])
  }

  @Test func twoNewHandsOnOneSideSplitByEvidence() {
    var identity = HandIdentity()
    let inner = hand(mirroredX: 0.6, side: .right)
    let outer = hand(mirroredX: 0.8, side: .right, chirality: .unknown)
    #expect(assign(&identity, [inner, outer], frame: 0) == [.right: 0, .left: 1])
    var unknown = HandIdentity()
    let a = hand(mirroredX: 0.6, chirality: .unknown)
    let b = hand(mirroredX: 0.8, chirality: .unknown)
    #expect(assign(&unknown, [a, b], frame: 0) == [.left: 0, .right: 1])
  }

  @Test func keepsTheTwoLargestHands() {
    var identity = HandIdentity()
    let background = hand(mirroredX: 0.5, y: 0.8, scale: 0.05)
    let left = hand(mirroredX: 0.3, side: .left)
    let right = hand(mirroredX: 0.7, side: .right)
    #expect(assign(&identity, [background, left, right], frame: 0) == [.left: 1, .right: 2])
  }

  @Test func neverPutsTwoHandsOnOneSide() {
    var identity = HandIdentity()
    var noise = Noise()
    let chiralities: [Chirality] = [.left, .right, .unknown]
    for frame in 0..<2000 {
      let count = Int((noise.next() + 1) * 1.99)
      let hands = (0..<count).map { _ in
        hand(
          mirroredX: 0.5 + 0.5 * noise.next(),
          y: 0.5 + 0.3 * noise.next(),
          chirality: chiralities[Int((noise.next() + 1) * 1.49)],
          scale: 0.15 + 0.05 * noise.next()
        )
      }
      let result = assign(&identity, hands, frame: frame)
      #expect(Set(result.values).count == result.count)
      #expect(result.count == min(count, 2))
    }
  }

  @Test func theBackOfTheHandDoesNotVote() {
    var identity = HandIdentity()
    for frame in 0..<5 {
      #expect(assign(&identity, [hand(mirroredX: 0.7)], frame: frame) == [.right: 0])
    }
    var back = SyntheticHand.make(.open, side: .right, center: [0.3, 0.5], scale: 0.2, yaw: .pi)
    back.chirality = .left
    for frame in 5..<60 {
      #expect(assign(&identity, [back], frame: frame) == [.right: 0])
    }
  }

  @Test func unsureHandsDoNotVote() {
    var identity = HandIdentity()
    for frame in 0..<40 {
      var shaky = SyntheticHand.make(.open, side: .right, center: [0.3, 0.5], scale: 0.2, confidence: 0.45)
      shaky.chirality = .left
      #expect(assign(&identity, [shaky], frame: frame) == [.right: 0])
    }
  }

  @Test func aHandPlacedOnTheWrongSideIsStillCorrectedByTheVote() {
    var identity = HandIdentity()
    let right = hand(mirroredX: 0.3, side: .right, chirality: .right)
    for frame in 0..<11 {
      #expect(assign(&identity, [right], frame: frame) == [.left: 0])
    }
    #expect(assign(&identity, [right], frame: 11) == [.right: 0])
    for frame in 12..<40 {
      #expect(assign(&identity, [right], frame: frame) == [.right: 0])
    }
  }
}
