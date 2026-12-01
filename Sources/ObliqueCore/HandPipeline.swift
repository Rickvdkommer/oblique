import simd

/// Turns Vision frames into one smoothed, gated reading per performer hand.
/// Not thread-safe: call from one serial queue.
public final class HandPipeline {
  public var settings: HandSettings {
    didSet { identity.memory = Self.identityMemory(settings) }
  }
  private var identity: HandIdentity
  private var trackers: [HandSide: SideTracker] = [:]

  public init(settings: HandSettings) {
    self.settings = settings
    identity = HandIdentity(memory: Self.identityMemory(settings))
  }

  public func process(_ frame: HandFrame) -> [HandSide: HandReading] {
    let measurements = frame.hands.map { HandMeasurement.measure($0, aspect: frame.aspect) }
    let matches = identity.assign(
      frame.hands,
      measurements: measurements,
      time: frame.timestamp,
      invertChirality: settings.invertChirality,
      calibration: settings.calibration
    )
    var readings: [HandSide: HandReading] = [:]
    for side in HandSide.allCases {
      let detection = matches[side].map {
        SideTracker.Detection(hand: frame.hands[$0.index], measurement: measurements[$0.index], continued: $0.continued)
      }
      readings[side] = trackers[side, default: SideTracker(side: side)]
        .update(detection, time: frame.timestamp, aspect: frame.aspect, settings: settings)
    }
    return readings
  }

  public func reset() {
    identity.reset()
    trackers = [:]
  }

  static func identityMemory(_ settings: HandSettings) -> Double {
    settings.dropoutBridge + 0.05
  }
}

struct SideTracker {
  struct Detection {
    var hand: RawHand
    var measurement: HandMeasurement
    var continued: Bool
  }

  struct Sample {
    var time: Double
    /// Aspect-corrected, unsmoothed.
    var palm: SIMD2<Float>
    /// Over the preceding ~100 ms, image heights per second.
    var speed: Float
    var features: [HandFeature: Float]
    var inControl: Bool
  }

  static let historyLength = 1.0
  static let speedWindow = 0.1
  static let exitWindow = 0.15
  static let restoreWindow = 0.6
  static let preGestureLead = 0.2
  static let timeTolerance = 1e-3
  static let steadySpeed: Float = 0.5
  static let downwardExitSpeed: Float = 0.2
  static let armingConfidence: Float = 0.5
  static let frameTop: Float = 0.92

  let side: HandSide
  var status = HandStatus.notSeen
  var everInControl = false
  var inZone = false
  var armingSince: Double?
  var armedAt: Double?
  var lastSeen = -Double.infinity
  var features: [HandFeature: Float] = [:]
  var smoothers: [HandFeature: OneEuroFilter] = [:]
  var orientation = PalmOrientation()
  var preGestureFeatures: [HandFeature: Float]?
  var counter = FingerCounter()
  var history: [Sample] = []

  init(side: HandSide) {
    self.side = side
  }

  var inControl: Bool {
    status.isInControl
  }

  mutating func update(_ detection: Detection?, time: Double, aspect: Float, settings: HandSettings) -> HandReading {
    guard let detection else {
      if inControl && time - lastSeen <= settings.dropoutBridge + Self.timeTolerance {
        counter.skip(time: time)
        return reading(nil)
      }
      lose(time: time)
      return reading(nil)
    }

    if !detection.continued || status == .notSeen || status == .holding {
      lose(time: time)
      reacquire()
    }
    lastSeen = time
    let measurement = detection.measurement
    let palmY = measurement.palmCenter.y
    inZone = palmY >= settings.zoneLine + (inZone ? -settings.zoneHysteresis : settings.zoneHysteresis)
    let calibration = settings.calibration[side] ?? HandCalibration()
    turn(measurement, calibration: calibration, time: time)

    guard measurement.keyConfidence >= HandMeasurement.confidenceFloor else {
      if inControl && inZone {
        status = .lowConfidence
        counter.skip(time: time)
      } else {
        if inControl {
          leaveControl(downward: true)
        }
        status = inZone ? .arming : .outsideZone
        armingSince = nil
      }
      return reading(detection)
    }

    let raw: [HandFeature: Float] = [
      .openness: HandMeasurement.openness(extensionRatio: measurement.extensionRatio, calibration: calibration),
      .pinch: (1 - (measurement.pinchRatio - 0.1) / 0.5).clamped(),
      .height: ((palmY - settings.zoneLine) / (Self.frameTop - settings.zoneLine)).clamped(),
      .x: 1 - measurement.palmCenter.x,
      .roll: measurement.roll,
    ]
    var smoothed: [HandFeature: Float] = [:]
    for (feature, value) in raw {
      smoothed[feature] = smoothers[feature, default: OneEuroFilter()].filter(value, time: time)
    }
    let palm = SIMD2(measurement.palmCenter.x * aspect, palmY)
    let speed = palmSpeed(at: time, palm: palm)

    if !inZone {
      if inControl {
        leaveControl(downward: true)
      }
      status = .outsideZone
      armingSince = nil
    } else if !inControl {
      if measurement.palmConfidence >= HandMeasurement.confidenceFloor && measurement.keyConfidence >= Self.armingConfidence {
        let since = armingSince ?? time
        armingSince = since
        if time - since + Self.timeTolerance >= settings.armingTime {
          status = .inControl
          everInControl = true
          armedAt = time
          armingSince = nil
          history.removeAll(where: \.inControl)
        } else {
          status = .arming
        }
      } else {
        status = .arming
        armingSince = nil
      }
    } else {
      status = .inControl
    }

    if status == .inControl {
      features = smoothed
      counter.update(measurement, facing: orientation.facing, palmSpeed: speed, calibration: calibration, time: time)
    }
    history.append(Sample(time: time, palm: palm, speed: speed, features: smoothed, inControl: status == .inControl))
    history.removeAll { $0.time < time - Self.historyLength }
    return reading(detection)
  }

  func reading(_ detection: Detection?) -> HandReading {
    HandReading(
      side: side,
      status: status,
      features: features,
      preGestureFeatures: preGestureFeatures,
      digits: inControl ? counter.digits : FingerCounter.unknownDigits,
      fingerCount: inControl ? counter.count : nil,
      countCandidate: inControl ? counter.candidate : nil,
      candidateSince: inControl ? counter.candidateSince : nil,
      palmFacing: detection != nil || inControl ? orientation.facing : .unclear,
      armedAt: inControl ? armedAt : nil,
      displayJoints: detection?.hand.joints.map { JointPoint(x: 1 - $0.x, y: $0.y, confidence: $0.confidence) } ?? [],
      confidence: detection?.measurement.keyConfidence ?? 0
    )
  }

  /// Palm orientation runs on every detection, before the confidence gate: side-on frames are often low
  /// confidence. Turning away captures the features from just before the turn began.
  mutating func turn(_ measurement: HandMeasurement, calibration: HandCalibration, time: Double) {
    let wasAway = orientation.facing == .away
    orientation.update(area: PalmOrientation.area(measurement, side: side, calibration: calibration), time: time)
    switch orientation.facing {
    case .toward:
      preGestureFeatures = nil
    case .away where !wasAway && inControl:
      preGestureFeatures = controlFeatures(before: (orientation.turnStartedAt ?? time) - Self.preGestureLead)
    default:
      break
    }
  }

  mutating func lose(time: Double) {
    if inControl {
      leaveControl(downward: exitIsDownward())
    }
    status = everInControl ? .holding : .notSeen
    armingSince = nil
  }

  mutating func reacquire() {
    smoothers = [:]
    orientation = PalmOrientation()
    counter.reset()
    preGestureFeatures = nil
    history = []
    inZone = false
    armingSince = nil
  }

  /// Downward exits restore the last steady values from before the drop; other exits keep the last values.
  mutating func leaveControl(downward: Bool) {
    if downward, let restored = restoredFeatures() {
      features = restored
    }
    counter.reset()
    preGestureFeatures = nil
    armedAt = nil
    armingSince = nil
  }

  var controlHistory: [Sample] {
    history.filter(\.inControl)
  }

  func restoredFeatures() -> [HandFeature: Float]? {
    let samples = controlHistory
    guard let last = samples.last else { return nil }
    let window = samples.filter { $0.time >= last.time - Self.restoreWindow - Self.timeTolerance }
    return (window.last { $0.speed < Self.steadySpeed } ?? window.first)?.features
  }

  func exitIsDownward() -> Bool {
    let samples = controlHistory
    guard let last = samples.last,
      let start = samples.last(where: { $0.time <= last.time - Self.exitWindow + Self.timeTolerance }) ?? samples.first,
      last.time > start.time
    else { return false }
    let velocity = (last.palm - start.palm) / Float(last.time - start.time)
    return velocity.y < -Self.downwardExitSpeed && -velocity.y >= abs(velocity.x)
  }

  func controlFeatures(before time: Double) -> [HandFeature: Float]? {
    let samples = controlHistory
    return (samples.last { $0.time <= time + Self.timeTolerance } ?? samples.first)?.features
  }

  func palmSpeed(at time: Double, palm: SIMD2<Float>) -> Float {
    guard let reference = history.last(where: { $0.time <= time - Self.speedWindow + Self.timeTolerance }) ?? history.first,
      time > reference.time
    else { return 0 }
    return simd_distance(palm, reference.palm) / Float(time - reference.time)
  }
}
