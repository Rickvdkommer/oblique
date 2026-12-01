import CoreVideo
import Foundation
import ObliqueCore
import os

public struct HandSnapshot: Sendable {
  public var readings: [HandSide: HandReading]
  public var hud: PlayHUD
  public var rawHands: [RawHand]
  public var aspect: Float
  /// Frames the camera delivered in the last second.
  public var fps: Double
  /// Frames analysed in the last second (a third of the camera rate while no hands are seen).
  public var analysisFps: Double
  /// Mean Vision + pipeline time per frame over the last second, in milliseconds.
  public var processingMs: Double
  public var trackerDiagnostics: String
  public var time: Double
}

/// Camera → Vision → HandPipeline → PlayController → parameters and chords, all on the
/// capture queue. The main thread sends changes in through a command queue and reads the
/// latest snapshot when it redraws.
public final class HandSession: @unchecked Sendable {
  public let camera = CameraCapture()

  private enum Command {
    case hands(HandSettings)
    case play(PlaySettings)
    case override(ParamRef, Float)
    case select(HandEffect)
    case stopChord
    case reset
  }

  private let tracker = HandTracker()
  private let pipeline: HandPipeline
  private let controller: PlayController
  private let sink: @Sendable (ParamRef, Float) -> Void
  private let chords: @Sendable (ChordChange) -> Void
  private let commands = OSAllocatedUnfairLock<[Command]>(initialState: [])
  private let latest = OSAllocatedUnfairLock<HandSnapshot?>(initialState: nil)
  private var sent: [ParamRef: Float] = [:]
  private var cameraTimes: [Double] = []
  private var frameTimes: [Double] = []
  private var processingTimes: [Double] = []
  private var lastHandTime = -Double.infinity
  private var frameIndex = 0

  /// With no hands in view for this long, only every third frame is analysed.
  static let idleAfter = 1.0

  /// - Parameters:
  ///   - sink: writes a parameter (lock-free; called on the capture queue).
  ///   - currentValue: reads a parameter's current value (for pickup when an effect is picked).
  ///   - chords: plays a chord change (called on the capture queue only).
  public init(
    hands: HandSettings,
    play: PlaySettings,
    sink: @escaping @Sendable (ParamRef, Float) -> Void,
    currentValue: @escaping @Sendable (ParamRef) -> Float,
    chords: @escaping @Sendable (ChordChange) -> Void
  ) {
    pipeline = HandPipeline(settings: hands)
    controller = PlayController(settings: play, currentValue: currentValue)
    self.sink = sink
    self.chords = chords
    camera.onFrame = { [weak self] buffer, time in
      self?.process(buffer, time: time)
    }
  }

  public func start(cameraID: String?) throws {
    try camera.configure(deviceID: cameraID)
    camera.start()
  }

  public func stop() {
    camera.stop()
  }

  public func update(hands: HandSettings) { enqueue(.hands(hands)) }
  public func update(play: PlaySettings) { enqueue(.play(play)) }
  public func select(_ effect: HandEffect) { enqueue(.select(effect)) }
  public func stopChord() { enqueue(.stopChord) }
  public func reset() { enqueue(.reset) }

  /// A manual change from the UI: the hand picks it up from there.
  public func override(_ ref: ParamRef, value: Float) { enqueue(.override(ref, value)) }

  public func snapshot() -> HandSnapshot? { latest.withLock { $0 } }

  private func enqueue(_ command: Command) {
    commands.withLock { $0.append(command) }
  }

  private func process(_ buffer: CVPixelBuffer, time: Double) {
    cameraTimes.append(time)
    cameraTimes.removeAll { $0 < time - 1 }
    frameIndex += 1
    if time - lastHandTime > Self.idleAfter, frameIndex % 3 != 0 { return }

    let pendingCommands = commands.withLock { queue in
      defer { queue.removeAll() }
      return queue
    }
    for command in pendingCommands {
      switch command {
      case .hands(let settings): pipeline.settings = settings
      case .play(let settings): controller.settings = settings
      case .override(let ref, let value):
        controller.override(ref, value: value)
        sent[ref] = value
      case .select(let effect): controller.select(effect)
      case .stopChord:
        if let change = controller.stopChord() { chords(change) }
      case .reset:
        pipeline.reset()
        controller.reset()
        sent.removeAll()
      }
    }

    let started = CFAbsoluteTimeGetCurrent()
    let frame = tracker.detect(buffer, time: time)
    if !frame.hands.isEmpty { lastHandTime = time }
    let readings = pipeline.process(frame)
    let output = controller.update(readings: readings, time: time)
    for (ref, value) in output.values where sent[ref] != value {
      sent[ref] = value
      sink(ref, value)
    }
    if let change = output.chord { chords(change) }

    frameTimes.append(time)
    processingTimes.append((CFAbsoluteTimeGetCurrent() - started) * 1000)
    let before = frameTimes.count
    frameTimes.removeAll { $0 < time - 1 }
    processingTimes.removeFirst(min(before - frameTimes.count, processingTimes.count))
    let snapshot = HandSnapshot(
      readings: readings,
      hud: output.hud,
      rawHands: frame.hands,
      aspect: frame.aspect,
      fps: Double(cameraTimes.count),
      analysisFps: Double(frameTimes.count),
      processingMs: processingTimes.reduce(0, +) / Double(max(processingTimes.count, 1)),
      trackerDiagnostics: tracker.diagnostics,
      time: time
    )
    latest.withLock { $0 = snapshot }
  }
}
