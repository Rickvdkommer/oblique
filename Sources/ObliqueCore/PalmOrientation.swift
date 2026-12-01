/// Which side of one hand faces the camera, from its signed palm area, holding through
/// edge-on and mid-turn frames for a moment before giving up.
struct PalmOrientation {
  static let towardArea: Float = 0.5
  static let awayArea: Float = -0.35
  static let awayFrames = 3
  /// Palm width ratio relative to the calibrated one inside which the area can be trusted.
  static let widthBand: ClosedRange<Float> = 0.6...1.5
  static let defaultWidthRatio: Float = 0.72
  static let hold = 0.4
  static let timeTolerance = 1e-3

  private(set) var facing = PalmFacing.unclear
  /// When the palm stopped clearly facing the camera, if it was facing it before; kept through the turn.
  private(set) var turnStartedAt: Double?
  private var awayStreak = 0
  private var unsureSince: Double?

  /// The signed palm area, positive with the palm toward the camera, or nil when the palm is too narrow
  /// (edge-on) or too wide (fingers pointing at the camera) to tell.
  static func area(_ measurement: HandMeasurement, side: HandSide, calibration: HandCalibration) -> Float? {
    let width = measurement.palmWidthRatio / (calibration.palmWidthRatio ?? defaultWidthRatio)
    guard widthBand.contains(width) else { return nil }
    return measurement.signedPalmArea * (calibration.palmSign ?? (side == .right ? 1 : -1))
  }

  static func isToward(_ measurement: HandMeasurement, side: HandSide, calibration: HandCalibration) -> Bool {
    (area(measurement, side: side, calibration: calibration) ?? 0) > towardArea
  }

  mutating func update(area: Float?, time: Double) {
    if let area, area > Self.towardArea {
      facing = .toward
      turnStartedAt = nil
      awayStreak = 0
      unsureSince = nil
      return
    }
    if facing == .toward && turnStartedAt == nil {
      turnStartedAt = time
    }
    awayStreak = (area ?? 0) < Self.awayArea ? awayStreak + 1 : 0
    if awayStreak >= Self.awayFrames {
      facing = .away
      unsureSince = nil
      return
    }
    let since = unsureSince ?? time
    unsureSince = since
    if time - since + Self.timeTolerance >= Self.hold {
      facing = .unclear
    }
  }
}
