import simd

/// Decides which detected hand is the performer's left and which the right:
/// continuity first, then screen side, with Vision's chirality as a slow majority vote.
public struct HandIdentity: Sendable {
  public struct Match: Sendable, Equatable {
    /// Index into the frame's hands.
    public var index: Int
    /// False when this hand was not on this side before (new, re-acquired or swapped).
    public var continued: Bool
  }

  struct Track: Sendable {
    var palm: SIMD2<Float>
    var lastSeen: Double
    var votes: [HandSide]
    /// The palm has faced the camera since the track began. From then on only palm-toward frames
    /// vote: a hand's back looks like the other hand's palm, so Vision's chirality flips with it.
    var palmShown: Bool
  }

  static let continuityRadius: Float = 0.25
  static let sideBand: ClosedRange<Float> = 0.45...0.55
  static let voteWindow = 15
  static let voteMajority = 12
  static let votingConfidence: Float = 0.5

  /// How long an unseen hand stays matchable by continuity; at least the dropout bridge.
  public var memory: Double
  var tracks: [HandSide: Track] = [:]

  public init(memory: Double = 0.25) {
    self.memory = memory
  }

  public mutating func reset() {
    tracks = [:]
  }

  public mutating func assign(
    _ hands: [RawHand],
    measurements: [HandMeasurement],
    time: Double,
    invertChirality: Bool,
    calibration: [HandSide: HandCalibration] = [:]
  ) -> [HandSide: Match] {
    func vote(_ index: Int) -> HandSide? {
      switch hands[index].chirality {
      case .left: invertChirality ? .right : .left
      case .right: invertChirality ? .left : .right
      case .unknown: nil
      }
    }
    func palm(_ index: Int) -> SIMD2<Float> { measurements[index].palmCenter }
    func mirroredX(_ index: Int) -> Float { 1 - palm(index).x }
    func palmToward(_ index: Int, as side: HandSide) -> Bool {
      PalmOrientation.isToward(measurements[index], side: side, calibration: calibration[side] ?? HandCalibration())
    }

    let candidates = Array(hands.indices.sorted { measurements[$0].handScale > measurements[$1].handScale }.prefix(2))
    var origin: [Int: HandSide] = [:]
    let live = tracks.filter { time - $0.value.lastSeen <= memory }
    let pairs = candidates.flatMap { index in
      live.map { (index: index, side: $0.key, distance: simd_distance(palm(index), $0.value.palm)) }
    }
    for pair in pairs.filter({ $0.distance < Self.continuityRadius }).sorted(by: { $0.distance < $1.distance })
    where origin[pair.index] == nil && !origin.values.contains(pair.side) {
      origin[pair.index] = pair.side
    }
    var sides = origin

    func preferred(_ index: Int) -> HandSide {
      if mirroredX(index) > Self.sideBand.upperBound { return .right }
      if mirroredX(index) < Self.sideBand.lowerBound { return .left }
      if let side = vote(index) { return side }
      let nearest = tracks.min { simd_distance($0.value.palm, palm(index)) < simd_distance($1.value.palm, palm(index)) }
      return nearest?.key ?? (mirroredX(index) >= 0.5 ? .right : .left)
    }
    func evidence(_ index: Int, for side: HandSide) -> Float {
      let offset = side == .right ? mirroredX(index) - 0.5 : 0.5 - mirroredX(index)
      return (vote(index) == side ? 1 : 0) + offset
    }
    let fresh = candidates.filter { sides[$0] == nil }
    if let taken = sides.values.first {
      for index in fresh {
        sides[index] = taken.opposite
      }
    } else if fresh.count == 2 {
      let (a, b) = (fresh[0], fresh[1])
      let side = preferred(a)
      let aKeeps = preferred(b) != side || evidence(a, for: side) >= evidence(b, for: side)
      sides[a] = aKeeps ? side : side.opposite
      sides[b] = aKeeps ? side.opposite : side
    } else if let index = fresh.first {
      sides[index] = preferred(index)
    }

    var votes: [Int: [HandSide]] = [:]
    for (index, side) in sides {
      let track = origin[index].flatMap { live[$0] }
      var history = track?.votes ?? []
      let frozen = measurements[index].keyConfidence < Self.votingConfidence
        || (track?.palmShown == true && !palmToward(index, as: side))
      if !frozen, let side = vote(index) {
        history.append(side)
      }
      votes[index] = Array(history.suffix(Self.voteWindow))
    }
    func support(_ index: Int, _ side: HandSide) -> Int {
      votes[index, default: []].count { $0 == side }
    }
    for index in candidates {
      guard let side = sides[index] else { continue }
      let other = side.opposite
      let against = support(index, other)
      guard against >= Self.voteMajority else { continue }
      if let occupant = sides.first(where: { $0.value == other })?.key {
        guard against > support(occupant, other) else { continue }
        sides[occupant] = side
      }
      sides[index] = other
    }

    tracks = tracks.filter { !origin.values.contains($0.key) }
    for (index, side) in sides {
      let shown = (origin[index] == side && live[side]?.palmShown == true) || palmToward(index, as: side)
      tracks[side] = Track(palm: palm(index), lastSeen: time, votes: votes[index, default: []], palmShown: shown)
    }
    return sides.reduce(into: [:]) { result, entry in
      result[entry.value] = Match(index: entry.key, continued: origin[entry.key] == entry.value)
    }
  }
}

extension HandSide {
  public var opposite: HandSide {
    self == .left ? .right : .left
  }
}
