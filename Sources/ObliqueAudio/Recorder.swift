import AVFoundation

/// Records the main mixer to a 24-bit WAV at the engine's actual sample rate.
@MainActor
public final class Recorder {
  public private(set) var url: URL?
  public private(set) var startedAt: Date?
  private var file: AVAudioFile?
  private weak var node: AVAudioMixerNode?

  public init() {}

  public var isRecording: Bool { file != nil }

  public func start(engine: AVAudioEngine) throws -> URL {
    let node = engine.mainMixerNode
    let format = node.outputFormat(forBus: 0)
    let folder = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("Oblique")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
    let url = folder.appendingPathComponent("Oblique \(stamp).wav")
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: format.sampleRate,
      AVNumberOfChannelsKey: format.channelCount,
      AVLinearPCMBitDepthKey: 24,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    Self.install(on: node, format: format, file: file)
    self.file = file
    self.node = node
    self.url = url
    startedAt = Date()
    return url
  }

  public func stop() {
    node?.removeTap(onBus: 0)
    file?.close()
    file = nil
    startedAt = nil
  }

  /// Built outside the main actor: the tap runs on an audio-engine thread.
  nonisolated private static func install(on node: AVAudioMixerNode, format: AVAudioFormat, file: AVAudioFile) {
    let frames = AVAudioFrameCount(format.sampleRate * 0.2)
    node.installTap(onBus: 0, bufferSize: frames, format: format) { @Sendable buffer, _ in
      try? file.write(from: buffer)
    }
  }
}
