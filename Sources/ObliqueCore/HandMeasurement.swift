import Foundation
import simd

/// Scale- and roll-invariant shape measurements of one hand, computed in aspect-corrected
/// coordinates (x × aspect, y) so distances are in units of image height.
public struct HandMeasurement: Sendable {
  /// Index, middle, ring, little: fingertip→wrist ÷ knuckle→wrist.
  public var fingerExtensions: [Float]
  /// Index, middle, ring, little: how far the tip lies beyond the PIP along the wrist→knuckle
  /// direction, ÷ handScale. Negative when the tip folds back toward the palm.
  public var tipReach: [Float]
  /// Mean extension of middle, ring and little (the thumb-side fingers are left out so counting doesn't move it).
  public var extensionRatio: Float
  public var thumb: ThumbShape
  /// cross(wrist→index knuckle, wrist→little knuckle) ÷ |wrist→middle knuckle|² with y up: positive for a right
  /// palm (or a left hand's back) facing the camera, shrinking toward 0 as the hand turns edge-on.
  public var signedPalmArea: Float
  /// |index knuckle − little knuckle| ÷ |wrist − middle knuckle|: narrows as the hand turns sideways,
  /// widens as the fingers tilt toward the camera.
  public var palmWidthRatio: Float
  /// Largest palm bone-length reference; tilting the hand only shortens lengths, so the max is robust.
  public var handScale: Float
  /// Thumb tip to index tip ÷ handScale.
  public var pinchRatio: Float
  /// Mean of wrist and knuckles in unmirrored normalized image coordinates.
  public var palmCenter: SIMD2<Float>
  /// Wrist→middle knuckle angle from vertical in the mirrored view, ±60° mapped to ±1.
  public var roll: Float
  public var keyConfidence: Float
  /// Lowest confidence among the wrist, the four knuckles and the thumb's base.
  public var palmConfidence: Float
  /// Thumb, index, middle, ring, little: the lower confidence of the tip and the PIP (thumb: IP).
  public var digitConfidence: [Float]

  static let fingers: [(knuckle: HandJoint, pip: HandJoint, tip: HandJoint)] = [
    (.indexMCP, .indexPIP, .indexTip), (.middleMCP, .middlePIP, .middleTip),
    (.ringMCP, .ringPIP, .ringTip), (.littleMCP, .littlePIP, .littleTip),
  ]
  static let palmJoints: [HandJoint] = [.wrist, .indexMCP, .middleMCP, .ringMCP, .littleMCP]
  static let keyJoints: [HandJoint] = palmJoints + [.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
  static let knuckleSpanWeight: Float = 1.4
  static let fullRoll: Float = .pi / 3
  static let confidenceFloor: Float = 0.3

  public static func measure(_ hand: RawHand, aspect: Float) -> HandMeasurement {
    func point(_ joint: HandJoint) -> SIMD2<Float> {
      SIMD2(hand[joint].x * aspect, hand[joint].y)
    }
    func distance(_ a: HandJoint, _ b: HandJoint) -> Float {
      simd_distance(point(a), point(b))
    }
    func unit(_ vector: SIMD2<Float>) -> SIMD2<Float> {
      vector / max(simd_length(vector), .ulpOfOne)
    }

    let wrist = point(.wrist)
    let extensions = fingers.map { distance($0.tip, .wrist) / max(distance($0.knuckle, .wrist), .ulpOfOne) }
    let scale = max(
      distance(.wrist, .indexMCP),
      distance(.wrist, .middleMCP),
      distance(.wrist, .littleMCP),
      distance(.indexMCP, .littleMCP) * knuckleSpanWeight
    )
    let size = max(scale, .ulpOfOne)
    let reach = fingers.map { simd_dot(point($0.tip) - point($0.pip), unit(point($0.knuckle) - wrist)) / size }

    let axis = point(.middleMCP) - wrist
    let up = unit(axis)
    let knuckleSpan = point(.indexMCP) - point(.littleMCP)
    let sideways = unit(knuckleSpan - simd_dot(knuckleSpan, up) * up)
    let width = max(simd_length(knuckleSpan), .ulpOfOne)
    let base = point(.thumbMP) - point(.thumbCMC)
    let distal = point(.thumbTip) - point(.thumbIP)
    let cosine = simd_dot(base, distal) / max(simd_length(base) * simd_length(distal), .ulpOfOne)
    let thumbTip = point(.thumbTip)
    let thumb = ThumbShape(
      spread: simd_dot(thumbTip - point(.indexMCP), sideways) / width,
      bend: acos(cosine.clamped(-1, 1)) * 180 / .pi,
      clearance: [HandJoint.indexMCP, .indexPIP, .middlePIP].map { simd_distance(thumbTip, point($0)) }.min()! / size
    )

    let toIndex = point(.indexMCP) - wrist
    let toLittle = point(.littleMCP) - wrist
    let axisSquared = max(simd_length_squared(axis), .ulpOfOne)
    let palm = palmJoints.reduce(SIMD2<Float>.zero) { $0 + SIMD2(hand[$1].x, hand[$1].y) } / Float(palmJoints.count)
    func confidence(_ joints: [HandJoint]) -> Float {
      joints.map { hand[$0].confidence }.min()!
    }
    return HandMeasurement(
      fingerExtensions: extensions,
      tipReach: reach,
      extensionRatio: (extensions[1] + extensions[2] + extensions[3]) / 3,
      thumb: thumb,
      signedPalmArea: (toIndex.x * toLittle.y - toIndex.y * toLittle.x) / axisSquared,
      palmWidthRatio: width / max(simd_length(axis), .ulpOfOne),
      handScale: scale,
      pinchRatio: distance(.thumbTip, .indexTip) / size,
      palmCenter: palm,
      roll: (atan2(-axis.x, axis.y) / fullRoll).clamped(-1, 1),
      keyConfidence: keyJoints.reduce(0) { $0 + hand[$1].confidence } / Float(keyJoints.count),
      palmConfidence: confidence(palmJoints + [.thumbCMC]),
      digitConfidence: [confidence([.thumbTip, .thumbIP])] + fingers.map { confidence([$0.tip, $0.pip]) }
    )
  }

  /// 0 at the calibrated fist, 1 at the calibrated open hand.
  public static func openness(extensionRatio: Float, calibration: HandCalibration) -> Float {
    guard calibration.openExtension > calibration.fistExtension else { return 0.5 }
    return ((extensionRatio - calibration.fistExtension) / (calibration.openExtension - calibration.fistExtension)).clamped()
  }
}

extension Float {
  func clamped(_ low: Float = 0, _ high: Float = 1) -> Float {
    Swift.min(Swift.max(self, low), high)
  }
}
