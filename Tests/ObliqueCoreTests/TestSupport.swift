@testable import ObliqueCore

let wideAspect: Float = 16.0 / 9.0

extension HandSide {
  /// Unmirrored image x where this hand naturally sits (the right hand appears on the image's left).
  var imageX: Float { self == .right ? 0.3 : 0.7 }
}

func hand(
  _ fingers: SyntheticHand.Fingers,
  _ side: HandSide,
  y: Float = 0.55,
  x: Float? = nil,
  scale: Float = 0.2,
  roll: Float = 0,
  yaw: Float = 0,
  tilt: Float = 0,
  confidence: Float = 0.9,
  chirality: Chirality? = nil
) -> RawHand {
  SyntheticHand.make(
    fingers, side: side, center: [x ?? side.imageX, y], scale: scale, roll: roll, yaw: yaw, tilt: tilt,
    confidence: confidence, chirality: chirality)
}

func radians(_ degrees: Float) -> Float {
  degrees * .pi / 180
}

/// Palm y that reads as `height` with the default zone line.
func palmY(height: Float, zoneLine: Float = 0.2) -> Float {
  zoneLine + height * (0.92 - zoneLine)
}

func blend(_ a: RawHand, _ b: RawHand, _ t: Float) -> RawHand {
  let joints = zip(a.joints, b.joints).map {
    JointPoint(x: $0.x + ($1.x - $0.x) * t, y: $0.y + ($1.y - $0.y) * t, confidence: $0.confidence)
  }
  return RawHand(joints: joints, chirality: a.chirality)
}

/// Deterministic noise in -1...1.
struct Noise {
  var state: UInt64 = 0x9E37_79B9_7F4A_7C15

  mutating func next() -> Float {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Float(state >> 40) / Float(1 << 24) * 2 - 1
  }
}

/// Feeds a pipeline at 30 fps and keeps every reading.
final class Rig {
  let pipeline: HandPipeline
  private(set) var frame = 0
  private(set) var log: [[HandSide: HandReading]] = []

  init(settings: HandSettings = HandSettings()) {
    pipeline = HandPipeline(settings: settings)
  }

  var time: Double { Double(frame) / 30 }
  var last: [HandSide: HandReading] { log.last ?? [:] }
  var right: HandReading { last[.right]! }
  var left: HandReading { last[.left]! }

  @discardableResult
  func step(_ hands: [RawHand]) -> [HandSide: HandReading] {
    let readings = pipeline.process(HandFrame(timestamp: time, aspect: wideAspect, hands: hands))
    log.append(readings)
    frame += 1
    return readings
  }

  func run(_ frames: Int, _ hands: (Int) -> [RawHand]) {
    for index in 0..<frames {
      step(hands(index))
    }
  }

  func run(_ frames: Int, _ hands: [RawHand]) {
    run(frames) { _ in hands }
  }
}
