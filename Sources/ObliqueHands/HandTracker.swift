import CoreVideo
import ObliqueCore
import VideoToolbox
import Vision

/// Runs Vision's hand-pose request synchronously on the caller's queue (the capture
/// queue), so AVFoundation keeps dropping late frames while we're busy. Frames are
/// scaled down to 640 px wide on the GPU first: Vision is ~3x cheaper and hands at
/// playing distance are still large in the frame.
public final class HandTracker {
  private let request = VNDetectHumanHandPoseRequest()
  private var transfer: VTPixelTransferSession?
  private var pool: CVPixelBufferPool?
  private var poolSize = (width: 0, height: 0)

  static let analysisWidth = 640

  /// Last frame's timings for diagnostics: input size, scale ms, Vision ms.
  public private(set) var diagnostics = ""

  public init() {
    request.maximumHandCount = 2
    VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
  }

  deinit {
    if let transfer { VTPixelTransferSessionInvalidate(transfer) }
  }

  public func detect(_ pixelBuffer: CVPixelBuffer, time: Double) -> HandFrame {
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    let frame = HandFrame(timestamp: time, aspect: Float(width) / Float(max(height, 1)), hands: [])
    let t0 = CFAbsoluteTimeGetCurrent()
    let input = downscaled(pixelBuffer, width: width, height: height) ?? pixelBuffer
    let t1 = CFAbsoluteTimeGetCurrent()
    let handler = VNImageRequestHandler(cvPixelBuffer: input, orientation: .up, options: [:])
    do {
      try handler.perform([request])
    } catch {
      return frame
    }
    let t2 = CFAbsoluteTimeGetCurrent()
    diagnostics = String(format: "%dx%d→%dx%d scale %.1f ms vision %.1f ms", width, height,
                         CVPixelBufferGetWidth(input), CVPixelBufferGetHeight(input), (t1 - t0) * 1000, (t2 - t1) * 1000)
    var result = frame
    result.hands = (request.results ?? []).map(Self.rawHand)
    return result
  }

  private func downscaled(_ buffer: CVPixelBuffer, width: Int, height: Int) -> CVPixelBuffer? {
    guard let transfer, width > Self.analysisWidth else { return nil }
    let target = (width: Self.analysisWidth, height: (height * Self.analysisWidth / width) & ~1)
    if pool == nil || poolSize != target {
      let attributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: CVPixelBufferGetPixelFormatType(buffer),
        kCVPixelBufferWidthKey as String: target.width,
        kCVPixelBufferHeightKey as String: target.height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
      ]
      CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
      poolSize = target
    }
    guard let pool else { return nil }
    var output: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output)
    guard let output, VTPixelTransferSessionTransferImage(transfer, from: buffer, to: output) == noErr else { return nil }
    return output
  }

  static func rawHand(_ observation: VNHumanHandPoseObservation) -> RawHand {
    let points = (try? observation.recognizedPoints(.all)) ?? [:]
    let joints = HandJoint.allCases.map { joint -> JointPoint in
      guard let point = points[visionName(joint)] else { return JointPoint(x: 0, y: 0, confidence: 0) }
      return JointPoint(x: Float(point.location.x), y: Float(point.location.y), confidence: point.confidence)
    }
    let chirality: ObliqueCore.Chirality = switch observation.chirality {
    case .left: .left
    case .right: .right
    default: .unknown
    }
    return RawHand(joints: joints, chirality: chirality)
  }

  static func visionName(_ joint: HandJoint) -> VNHumanHandPoseObservation.JointName {
    switch joint {
    case .wrist: .wrist
    case .thumbCMC: .thumbCMC
    case .thumbMP: .thumbMP
    case .thumbIP: .thumbIP
    case .thumbTip: .thumbTip
    case .indexMCP: .indexMCP
    case .indexPIP: .indexPIP
    case .indexDIP: .indexDIP
    case .indexTip: .indexTip
    case .middleMCP: .middleMCP
    case .middlePIP: .middlePIP
    case .middleDIP: .middleDIP
    case .middleTip: .middleTip
    case .ringMCP: .ringMCP
    case .ringPIP: .ringPIP
    case .ringDIP: .ringDIP
    case .ringTip: .ringTip
    case .littleMCP: .littleMCP
    case .littlePIP: .littlePIP
    case .littleDIP: .littleDIP
    case .littleTip: .littleTip
    }
  }
}
