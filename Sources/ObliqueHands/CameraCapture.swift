import AVFoundation
import CoreMedia

public struct CameraDevice: Sendable, Hashable, Identifiable {
  public let id: String
  public let name: String
}

public enum CameraError: Error {
  case noCamera
  case cannotAddInput
}

/// 720p30 capture with frame dropping, Center Stage off and an unmirrored buffer.
/// Frames are delivered on a private serial queue via `onFrame`.
public final class CameraCapture: NSObject, @unchecked Sendable {
  public let session = AVCaptureSession()
  public private(set) var device: AVCaptureDevice?
  /// Set before `start()`; called on the capture queue.
  public var onFrame: (@Sendable (CVPixelBuffer, Double) -> Void)?

  private let queue = DispatchQueue(label: "oblique.camera", qos: .userInteractive)
  private let output = AVCaptureVideoDataOutput()

  public static func devices() -> [CameraDevice] {
    discovery().devices.map { CameraDevice(id: $0.uniqueID, name: $0.localizedName) }
  }

  public static var authorized: Bool {
    AVCaptureDevice.authorizationStatus(for: .video) == .authorized
  }

  public static func requestAccess() async -> Bool {
    await AVCaptureDevice.requestAccess(for: .video)
  }

  private static func discovery() -> AVCaptureDevice.DiscoverySession {
    AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
      mediaType: .video,
      position: .unspecified
    )
  }

  public func configure(deviceID: String?) throws {
    let devices = Self.discovery().devices
    guard let device = devices.first(where: { $0.uniqueID == deviceID })
      ?? devices.first(where: { $0.deviceType == .builtInWideAngleCamera })
      ?? devices.first
    else { throw CameraError.noCamera }

    session.beginConfiguration()
    defer { session.commitConfiguration() }
    session.inputs.forEach(session.removeInput)
    if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }

    let input = try AVCaptureDeviceInput(device: device)
    guard session.canAddInput(input) else { throw CameraError.cannotAddInput }
    session.addInput(input)

    if session.outputs.isEmpty {
      // Asking for 720p explicitly keeps the built-in camera off its 1080p mode.
      output.videoSettings = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        kCVPixelBufferWidthKey as String: 1280,
        kCVPixelBufferHeightKey as String: 720,
      ]
      output.alwaysDiscardsLateVideoFrames = true
      output.setSampleBufferDelegate(self, queue: queue)
      if session.canAddOutput(output) { session.addOutput(output) }
    }
    if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
      connection.automaticallyAdjustsVideoMirroring = false
      connection.isVideoMirrored = false
    }

    try Self.lockFrameRate(device)

    if device.activeFormat.isCenterStageSupported {
      AVCaptureDevice.centerStageControlMode = .app
      AVCaptureDevice.isCenterStageEnabled = false
    }
    self.device = device
  }

  public func start() {
    queue.async {
      self.session.startRunning()
      if let device = self.device { try? Self.lockFrameRate(device) }
    }
  }

  /// Fixed 30 fps so low light can't stretch exposure and slow tracking. Starting the
  /// session can reset frame durations, so this runs again after `startRunning()`.
  private static func lockFrameRate(_ device: AVCaptureDevice) throws {
    let thirty = CMTime(value: 1, timescale: 30)
    guard device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) else { return }
    try device.lockForConfiguration()
    device.activeVideoMinFrameDuration = thirty
    device.activeVideoMaxFrameDuration = thirty
    device.unlockForConfiguration()
  }

  public func stop() {
    queue.async { self.session.stopRunning() }
  }

  public var formatSummary: String {
    guard let device else { return "no device" }
    let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
    let ranges = device.activeFormat.videoSupportedFrameRateRanges.map { "\($0.minFrameRate)-\($0.maxFrameRate)" }.joined(separator: ",")
    return "\(dimensions.width)x\(dimensions.height) ranges \(ranges) min \(device.activeVideoMinFrameDuration.seconds) max \(device.activeVideoMaxFrameDuration.seconds)"
  }

  /// System camera effects that would disturb hand tracking.
  public var effectWarnings: [String] {
    guard let device else { return [] }
    var warnings: [String] = []
    if device.isPortraitEffectActive { warnings.append("Portrait blur is on") }
    if device.isBackgroundReplacementActive { warnings.append("Background replacement is on") }
    if device.isStudioLightActive { warnings.append("Studio Light is on") }
    return warnings
  }
}

extension CameraCapture: AVCaptureVideoDataOutputSampleBufferDelegate {
  public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    onFrame?(pixelBuffer, CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds)
  }
}
