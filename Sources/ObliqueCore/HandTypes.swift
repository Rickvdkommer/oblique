import Foundation

public enum HandJoint: Int, CaseIterable, Sendable, Codable {
  case wrist
  case thumbCMC, thumbMP, thumbIP, thumbTip
  case indexMCP, indexPIP, indexDIP, indexTip
  case middleMCP, middlePIP, middleDIP, middleTip
  case ringMCP, ringPIP, ringDIP, ringTip
  case littleMCP, littlePIP, littleDIP, littleTip
}

/// A joint in normalized image coordinates of the UNMIRRORED camera image:
/// x 0...1 left to right, y 0...1 bottom to top (Vision's convention).
public struct JointPoint: Sendable, Equatable, Codable {
  public var x: Float
  public var y: Float
  public var confidence: Float

  public init(x: Float, y: Float, confidence: Float) {
    self.x = x
    self.y = y
    self.confidence = confidence
  }
}

public enum Chirality: Sendable, Equatable, Codable {
  case left, right, unknown
}

/// One detected hand as reported by Vision. `joints` is indexed by `HandJoint.rawValue`.
public struct RawHand: Sendable, Equatable {
  public var joints: [JointPoint]
  public var chirality: Chirality

  public init(joints: [JointPoint], chirality: Chirality) {
    self.joints = joints
    self.chirality = chirality
  }

  public subscript(_ joint: HandJoint) -> JointPoint {
    joints[joint.rawValue]
  }
}

public struct HandFrame: Sendable {
  /// Seconds, from the camera's presentation timestamp.
  public var timestamp: Double
  /// Image width / height, used to make distances isotropic.
  public var aspect: Float
  public var hands: [RawHand]

  public init(timestamp: Double, aspect: Float, hands: [RawHand]) {
    self.timestamp = timestamp
    self.aspect = aspect
    self.hands = hands
  }
}

/// The performer's anatomical hand.
public enum HandSide: String, Sendable, Codable, CaseIterable {
  case left, right
}

public enum HandStatus: String, Sendable, Codable {
  /// Not detected (after dropout bridging).
  case notSeen
  /// Detected, but its palm centre is below the control line.
  case outsideZone
  /// In the zone, waiting for its palm joints to stay confidently in view for the arming time (any pose).
  case arming
  /// Driving its mappings.
  case inControl
  /// Left control (exit or loss); its features are frozen at the restored values.
  case holding
  /// In the zone but key joints are below the confidence floor; features hold.
  case lowConfidence
}

public enum HandFeature: String, Sendable, Codable, CaseIterable {
  /// 0 = calibrated fist, 1 = calibrated open hand. Middle, ring and little fingers only.
  case openness
  /// 0 = thumb and index apart, 1 = touching.
  case pinch
  /// 0 = at the control line, 1 = top of the frame.
  case height
  /// 0 = performer's left edge, 1 = right edge (mirrored view).
  case x
  /// In-plane rotation of wrist to middle knuckle, -1 (tilted left) ... 1 (tilted right), 0 = upright.
  case roll
}


/// One digit's shape as the finger counter sees it.
public enum DigitState: String, Sendable, Codable {
  case extended
  case curled
  /// Never determined yet. A digit in its hysteresis band or briefly unsure reports its last state.
  case unknown
}

/// Which side of the hand faces the camera.
public enum PalmFacing: String, Sendable, Codable {
  /// Palm toward the camera: playing / setting.
  case toward
  /// Back of the hand toward the camera: the right hand's effect menu.
  case away
  /// Edge-on, fingers pointing at the camera, or mid-turn: counts and modes hold.
  case unclear
}

/// What the pipeline knows about one hand after a frame. Feature values are smoothed.
public struct HandReading: Sendable, Equatable {
  public var side: HandSide
  public var status: HandStatus
  public var features: [HandFeature: Float]
  /// Feature values from ~0.2 s before the palm started turning away, so the right hand's
  /// strength can be frozen where it was before the turn to the menu began.
  public var preGestureFeatures: [HandFeature: Float]?
  /// Thumb, index, middle, ring, little.
  public var digits: [DigitState]
  /// Extended digits this frame, or nil when the frame isn't valid for counting (a digit
  /// unsure, palm moving fast, palm unclear, joints not confident).
  public var fingerCount: Int?
  /// The count currently winning the window vote, and when it started winning.
  public var countCandidate: Int?
  public var candidateSince: Double?
  public var palmFacing: PalmFacing
  /// When this hand last came into control (armed); nil when not in control.
  public var armedAt: Double?
  /// Joints for drawing, already MIRRORED (x flipped) so they overlay a mirrored preview.
  public var displayJoints: [JointPoint]
  /// Mean confidence of the joints used for features.
  public var confidence: Float

  public init(
    side: HandSide,
    status: HandStatus,
    features: [HandFeature: Float] = [:],
    preGestureFeatures: [HandFeature: Float]? = nil,
    digits: [DigitState] = Array(repeating: .unknown, count: 5),
    fingerCount: Int? = nil,
    countCandidate: Int? = nil,
    candidateSince: Double? = nil,
    palmFacing: PalmFacing = .unclear,
    armedAt: Double? = nil,
    displayJoints: [JointPoint] = [],
    confidence: Float = 0
  ) {
    self.side = side
    self.status = status
    self.features = features
    self.preGestureFeatures = preGestureFeatures
    self.digits = digits
    self.fingerCount = fingerCount
    self.countCandidate = countCandidate
    self.candidateSince = candidateSince
    self.palmFacing = palmFacing
    self.armedAt = armedAt
    self.displayJoints = displayJoints
    self.confidence = confidence
  }
}

/// The thumb's shape in the palm's own frame (independent of which side faces the camera).
public struct ThumbShape: Sendable, Codable, Equatable {
  /// How far the tip sits beyond the index knuckle, sideways, in palm widths.
  public var spread: Float
  /// Angle between the thumb's base and tip segments, degrees.
  public var bend: Float
  /// Tip's shortest distance to the index knuckle / index PIP / middle PIP ÷ hand scale.
  public var clearance: Float

  public init(spread: Float, bend: Float, clearance: Float) {
    self.spread = spread
    self.bend = bend
    self.clearance = clearance
  }
}

/// Per-hand calibration. Extension ratios are fingertip→wrist ÷ knuckle→wrist; the
/// three shared values average the middle, ring and little fingers.
public struct HandCalibration: Sendable, Codable, Equatable {
  public var fistExtension: Float
  public var relaxedExtension: Float
  public var openExtension: Float
  /// Largest calibrated bone-length reference in aspect-corrected units, if calibrated.
  public var handScale: Float?
  /// Per finger (index, middle, ring, little) extension ratios for a fist and an open hand.
  public var fingerFist: [Float]?
  public var fingerOpen: [Float]?
  public var thumbFist: ThumbShape?
  public var thumbOpen: ThumbShape?
  /// Sign of the signed palm area with the palm toward the camera (+1 or -1).
  public var palmSign: Float?
  /// |indexMCP − littleMCP| ÷ |wrist − middleMCP| with the open palm toward the camera.
  public var palmWidthRatio: Float?

  public init(
    fistExtension: Float = 1.0,
    relaxedExtension: Float = 1.5,
    openExtension: Float = 1.95,
    handScale: Float? = nil,
    fingerFist: [Float]? = nil,
    fingerOpen: [Float]? = nil,
    thumbFist: ThumbShape? = nil,
    thumbOpen: ThumbShape? = nil,
    palmSign: Float? = nil,
    palmWidthRatio: Float? = nil
  ) {
    self.fistExtension = fistExtension
    self.relaxedExtension = relaxedExtension
    self.openExtension = openExtension
    self.handScale = handScale
    self.fingerFist = fingerFist
    self.fingerOpen = fingerOpen
    self.thumbFist = thumbFist
    self.thumbOpen = thumbOpen
    self.palmSign = palmSign
    self.palmWidthRatio = palmWidthRatio
  }

  /// Openness value (0...1) of the relaxed hand.
  public var relaxedOpenness: Float {
    guard openExtension > fistExtension else { return 0.5 }
    return min(max((relaxedExtension - fistExtension) / (openExtension - fistExtension), 0), 1)
  }
}

public struct HandSettings: Sendable, Codable, Equatable {
  public var calibration: [HandSide: HandCalibration]
  /// Control line in image y (0 bottom ... 1 top). Hands whose palm centre is above it count.
  public var zoneLine: Float
  public var zoneHysteresis: Float
  /// Set by the "raise your RIGHT hand" calibration step when Vision's chirality is flipped.
  public var invertChirality: Bool
  public var armingTime: Double
  public var dropoutBridge: Double

  public init(
    calibration: [HandSide: HandCalibration] = [.left: HandCalibration(), .right: HandCalibration()],
    zoneLine: Float = 0.2,
    zoneHysteresis: Float = 0.03,
    invertChirality: Bool = false,
    armingTime: Double = 0.25,
    dropoutBridge: Double = 0.2
  ) {
    self.calibration = calibration
    self.zoneLine = zoneLine
    self.zoneHysteresis = zoneHysteresis
    self.invertChirality = invertChirality
    self.armingTime = armingTime
    self.dropoutBridge = dropoutBridge
  }
}
