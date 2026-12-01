import Foundation
import simd

/// Anatomically plausible hands for tests and for the app's demo and snapshot modes.
public enum SyntheticHand {
  /// A hand shape: how far each finger curls and where the thumb is.
  public struct Fingers: Sendable, Equatable {
    public enum Thumb: Sendable, CaseIterable {
      /// Straight and out to the side.
      case abducted
      /// Loosely beside the palm.
      case relaxed
      /// Straight, resting against the side of the index finger.
      case adducted
      /// Folded across the palm over the curled fingers.
      case across
      /// Straight, pointing up and out.
      case up
    }

    /// Index, middle, ring, little: 0 straight, 0.5 relaxed, 1 curled into a fist.
    public var curl: [Float]
    public var thumb: Thumb

    public init(curl: [Float], thumb: Thumb) {
      self.curl = curl
      self.thumb = thumb
    }

    public static let open = Fingers(curl: [0, 0, 0, 0], thumb: .abducted)
    public static let relaxed = Fingers(curl: [0.5, 0.5, 0.5, 0.5], thumb: .relaxed)
    public static let fist = Fingers(curl: [1, 1, 1, 1], thumb: .across)

    /// Counting from the thumb: 1 = thumb, 2 = thumb + index … 5 = all. In "4" the ring finger
    /// stays half bent, as it does for most people while the little finger is folded.
    public static func thumbFirst(_ count: Int) -> Fingers {
      guard count > 0 else { return .fist }
      var curl: [Float] = (0..<4).map { $0 < count - 1 ? 0 : 1 }
      if count == 4 {
        curl[2] = 0.5
      }
      return Fingers(curl: curl, thumb: .abducted)
    }

    /// Counting from the index: 1 = index … 4 = all four fingers with the thumb across the palm, 5 = all.
    public static func indexFirst(_ count: Int) -> Fingers {
      guard count > 0 else { return .fist }
      return Fingers(curl: (0..<4).map { $0 < count ? 0 : 1 }, thumb: count == 5 ? .abducted : .across)
    }
  }

  /// A hand in unmirrored image coordinates. With no yaw the palm faces the camera: the performer's
  /// right hand appears on the image's left with its thumb toward the image centre.
  /// - Parameters:
  ///   - center: Palm centre (mean of wrist and knuckles) in unmirrored normalized image coordinates.
  ///   - scale: Wrist to middle knuckle, in image heights.
  ///   - roll: In-plane tilt in radians as seen in the mirrored view; positive leans right, like `HandFeature.roll`.
  ///   - yaw: Turn about the hand's vertical axis in radians; π shows the back of the hand.
  ///   - tilt: Turn about the knuckle line in radians; positive tips the fingers toward the camera.
  ///   - chirality: What Vision reports; defaults to the true side.
  public static func make(
    _ fingers: Fingers,
    side: HandSide,
    center: SIMD2<Float>,
    scale: Float,
    roll: Float = 0,
    yaw: Float = 0,
    tilt: Float = 0,
    aspect: Float = 16.0 / 9.0,
    confidence: Float = 0.9,
    chirality: Chirality? = nil
  ) -> RawHand {
    let points = skeleton(fingers)
    let knuckleLine = [HandJoint.indexMCP, .middleMCP, .ringMCP, .littleMCP].reduce(0) { $0 + points[$1.rawValue].y } / 4
    let farSide = confidence * max(0.2, abs(cos(yaw)))
    let joints = points.map { local in
      var point = side == .right ? local : SIMD3(-local.x, local.y, local.z)
      point = SIMD3(point.x * cos(yaw) + point.z * sin(yaw), point.y, point.z * cos(yaw) - point.x * sin(yaw))
      let rise = point.y - knuckleLine
      point = SIMD3(point.x, knuckleLine + rise * cos(tilt) - point.z * sin(tilt), point.z * cos(tilt) + rise * sin(tilt))
      let rolled = SIMD2(point.x * cos(roll) + point.y * sin(roll), point.y * cos(roll) - point.x * sin(roll))
      return JointPoint(
        x: center.x - rolled.x * scale / aspect,
        y: center.y + rolled.y * scale,
        confidence: point.z < 0 ? farSide : confidence
      )
    }
    return RawHand(joints: joints, chirality: chirality ?? (side == .right ? .right : .left))
  }

  struct Finger {
    let joints: [HandJoint]
    let length: Float
    let splayDegrees: Float
  }

  static let fingers = [
    Finger(joints: [.indexMCP, .indexPIP, .indexDIP, .indexTip], length: 0.95, splayDegrees: 4),
    Finger(joints: [.middleMCP, .middlePIP, .middleDIP, .middleTip], length: 0.98, splayDegrees: 0),
    Finger(joints: [.ringMCP, .ringPIP, .ringDIP, .ringTip], length: 0.97, splayDegrees: -2),
    Finger(joints: [.littleMCP, .littlePIP, .littleDIP, .littleTip], length: 0.96, splayDegrees: -4),
  ]
  static let phalanxShares: [Float] = [0.45, 0.3, 0.25]
  static let relaxedFlexion: [Float] = [25, 69, 98]
  static let fistFlexion: [Float] = [40, 120, 170]

  /// Cumulative flexion at the MCP, PIP and DIP joints: straight, relaxed and fist at curl 0, 0.5 and 1.
  static func flexionDegrees(curl: Float) -> [Float] {
    curl <= 0.5
      ? relaxedFlexion.map { $0 * curl / 0.5 }
      : zip(relaxedFlexion, fistFlexion).map { $0 + ($1 - $0) * (curl - 0.5) / 0.5 }
  }

  /// CMC, MP, IP and tip; z is toward the camera.
  static func thumb(_ thumb: Fingers.Thumb) -> [SIMD3<Float>] {
    switch thumb {
    case .abducted: [[-0.22, 0.2, 0.04], [-0.46, 0.4, 0.1], [-0.62, 0.56, 0.13], [-0.76, 0.7, 0.15]]
    case .relaxed: [[-0.22, 0.2, 0.05], [-0.4, 0.42, 0.18], [-0.5, 0.6, 0.26], [-0.55, 0.76, 0.3]]
    case .adducted: [[-0.22, 0.2, 0.04], [-0.35, 0.48, 0.1], [-0.39, 0.71, 0.12], [-0.39, 0.9, 0.13]]
    case .across: [[-0.2, 0.2, 0.05], [-0.36, 0.42, 0.2], [-0.22, 0.62, 0.32], [0, 0.7, 0.38]]
    case .up: [[-0.22, 0.2, 0.04], [-0.44, 0.42, 0.1], [-0.57, 0.61, 0.14], [-0.66, 0.78, 0.16]]
    }
  }

  /// Right hand in the mirrored view with the palm toward the camera, fingers up, wrist→middle
  /// knuckle = 1, palm centre at the origin. Flexion folds a finger toward the camera.
  static func skeleton(_ shape: Fingers) -> [SIMD3<Float>] {
    var points = [SIMD3<Float>](repeating: .zero, count: HandJoint.allCases.count)
    for (joint, position) in zip([HandJoint.wrist, .indexMCP, .middleMCP, .ringMCP, .littleMCP], [
      SIMD3<Float>(0, 0, 0), [-0.25, 0.96, 0], [0, 1, 0], [0.22, 0.95, 0], [0.42, 0.86, 0],
    ]) {
      points[joint.rawValue] = position
    }
    for (joint, position) in zip([HandJoint.thumbCMC, .thumbMP, .thumbIP, .thumbTip], thumb(shape.thumb)) {
      points[joint.rawValue] = position
    }
    for (finger, curl) in zip(fingers, shape.curl) {
      var point = points[finger.joints[0].rawValue]
      let length = finger.length * simd_length(point)
      let base = atan2(point.y, point.x) + finger.splayDegrees * .pi / 180
      let direction = SIMD2(cos(base), sin(base))
      for (segment, flexion) in flexionDegrees(curl: curl).enumerated() {
        let angle = flexion * .pi / 180
        let step = length * phalanxShares[segment]
        point += SIMD3(direction * step * cos(angle), step * sin(angle))
        points[finger.joints[segment + 1].rawValue] = point
      }
    }
    let palm = HandMeasurement.palmJoints.reduce(SIMD3<Float>.zero) { $0 + points[$1.rawValue] }
      / Float(HandMeasurement.palmJoints.count)
    return points.map { $0 - palm }
  }
}
