/// Counts the extended digits of one hand in control: each digit switches with hysteresis,
/// then a short window vote decides which count is being shown.
struct FingerCounter {
  static let extendedLevel: Float = 0.6
  static let curledLevel: Float = 0.35
  /// With the little finger folded the ring finger rarely straightens fully (thumb-first "4").
  static let ringExtendedLevel: Float = 0.45
  static let defaultFingerFist: Float = 0.95
  static let defaultFingerOpen: Float = 1.9
  static let minimumFingerSpan: Float = 0.2
  /// Thumb shapes whose 0.6 / 0.35 levels give the uncalibrated thresholds: extended below 35° bend,
  /// above 0.45 spread and 0.4 clearance; curled above 55°, below 0.2 spread or below 0.3 clearance.
  static let defaultThumbFist = ThumbShape(spread: -0.15, bend: 83, clearance: 0.16)
  static let defaultThumbOpen = ThumbShape(spread: 0.85, bend: 3, clearance: 0.56)
  /// Palm width (relative to calibrated) below which the hand is turned too far for the thumb's spread to mean anything.
  static let narrowPalm: Float = 0.6
  static let maxPalmSpeed: Float = 0.6
  static let countingConfidence: Float = 0.5
  static let window = 0.4
  static let majority = 0.8
  static let agreeingFrames = 3
  static let gapHold = 0.4
  static let timeTolerance = 1e-3

  /// Thumb, index, middle, ring, little as last decided. A digit whose joints are unsure keeps its
  /// state (curled fingertips often drop below the floor) and stays unknown until first decided.
  private var held = Self.unknownDigits
  /// This frame's view: `held`, or unknown where the joints contradict each other.
  private(set) var digits = Self.unknownDigits
  private(set) var count: Int?
  private(set) var candidate: Int?
  private(set) var candidateSince: Double?
  /// Valid frames in the window.
  private var votes: [(time: Double, count: Int)] = []
  /// The last valid counts, however old, until an invalid stretch outlasts the gap hold.
  private var recent: [Int] = []
  private var lastValid: Double?

  static let unknownDigits = [DigitState](repeating: .unknown, count: 5)

  mutating func reset() {
    self = FingerCounter()
  }

  mutating func update(
    _ measurement: HandMeasurement,
    facing: PalmFacing,
    palmSpeed: Float,
    calibration: HandCalibration,
    time: Double
  ) {
    let confident = measurement.digitConfidence.map { $0 >= HandMeasurement.confidenceFloor }
    let fist = calibration.fingerFist ?? []
    let open = calibration.fingerOpen ?? []
    func fingerLevel(_ finger: Int) -> Float {
      let calibrated = fist.indices.contains(finger) && open.indices.contains(finger)
        && open[finger] - fist[finger] >= Self.minimumFingerSpan
      let (low, high) = calibrated ? (fist[finger], open[finger]) : (Self.defaultFingerFist, Self.defaultFingerOpen)
      return (measurement.fingerExtensions[finger] - low) / (high - low)
    }
    func decideFinger(_ finger: Int, extendedAt: Float = Self.extendedLevel) {
      let digit = finger + 1
      guard confident[digit] else {
        digits[digit] = held[digit]
        return
      }
      let level = fingerLevel(finger)
      if level >= extendedAt {
        if measurement.tipReach[finger] > 0 {
          held[digit] = .extended
        } else if held[digit] == .extended {
          digits[digit] = .unknown
          return
        }
      } else if level <= Self.curledLevel {
        held[digit] = .curled
      }
      digits[digit] = held[digit]
    }

    decideThumb(measurement, confident: confident[0], calibration: calibration)
    for finger in [0, 1, 3] {
      decideFinger(finger)
    }
    let ringHelped = digits[4] == .curled && digits[2] == .extended
    decideFinger(2, extendedAt: ringHelped ? Self.ringExtendedLevel : Self.extendedLevel)

    let valid = !digits.contains(.unknown) && palmSpeed < Self.maxPalmSpeed && facing != .unclear
      && measurement.palmConfidence >= HandMeasurement.confidenceFloor
      && measurement.keyConfidence >= Self.countingConfidence
    count = valid ? digits.count { $0 == .extended } : nil
    vote(time: time)
  }

  /// A frame in control without a usable view of the hand (dropout, low confidence).
  mutating func skip(time: Double) {
    digits = Self.unknownDigits
    count = nil
    vote(time: time)
  }

  private mutating func decideThumb(_ measurement: HandMeasurement, confident: Bool, calibration: HandCalibration) {
    guard confident else {
      digits[0] = held[0]
      return
    }
    let shape = measurement.thumb
    let (fist, open) = (calibration.thumbFist, calibration.thumbOpen)
    func level(_ path: KeyPath<ThumbShape, Float>) -> Float {
      let (defaultLow, defaultHigh) = (Self.defaultThumbFist[keyPath: path], Self.defaultThumbOpen[keyPath: path])
      var (low, high) = (defaultLow, defaultHigh)
      if let fist, let open, (open[keyPath: path] - fist[keyPath: path]) / (defaultHigh - defaultLow) >= 0.5 {
        (low, high) = (fist[keyPath: path], open[keyPath: path])
      }
      return (shape[keyPath: path] - low) / (high - low)
    }
    let calibratedWidth = calibration.palmWidthRatio ?? PalmOrientation.defaultWidthRatio
    let turned = measurement.palmWidthRatio < Self.narrowPalm * calibratedWidth
    let levels = [level(\.bend), level(\.clearance)] + (turned ? [] : [level(\.spread)])
    if levels.allSatisfy({ $0 > Self.extendedLevel }) {
      held[0] = .extended
    } else if levels.contains(where: { $0 < Self.curledLevel }) {
      held[0] = .curled
    }
    digits[0] = held[0]
  }

  /// The winner is the count shown by the last three valid frames and by at least 80% of the valid
  /// frames in the last 0.4 s. Invalid frames keep it for up to 0.4 s.
  private mutating func vote(time: Double) {
    votes.removeAll { $0.time <= time - Self.window + Self.timeTolerance }
    guard let count else {
      if let lastValid, time - lastValid <= Self.gapHold + Self.timeTolerance { return }
      recent = []
      candidate = nil
      candidateSince = nil
      return
    }
    votes.append((time, count))
    recent = Array((recent + [count]).suffix(Self.agreeingFrames))
    lastValid = time
    let agreed = recent.count == Self.agreeingFrames && recent.allSatisfy { $0 == count }
    let share = Double(votes.count { $0.count == count }) / Double(votes.count)
    let winner = agreed && share >= Self.majority ? count : nil
    if winner != candidate {
      candidate = winner
      candidateSince = winner.map { _ in time }
    }
  }
}
