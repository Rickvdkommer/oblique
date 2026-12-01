import ObliqueCore
import SwiftUI

/// Measures each hand open, relaxed and closed (per finger, thumb, palm orientation), then
/// lets the left hand practise counting 1…5 with the new calibration live.
struct CalibrationView: View {
  let model: AppModel
  @Environment(\.dismiss) private var dismiss

  private enum Step: Int, CaseIterable {
    case rightOpen, rightRelaxed, rightFist, leftOpen, leftRelaxed, leftFist, practice, done

    var side: HandSide { rawValue < 3 ? .right : .left }

    var instruction: String {
      let hand = side == .right ? "RIGHT" : "LEFT"
      switch self {
      case .rightOpen, .leftOpen: return "Raise only your \(hand) hand above the line, palm to the camera, all five fingers spread wide."
      case .rightRelaxed, .leftRelaxed: return "Keep it there and let the \(hand) hand relax — the way it rests naturally."
      case .rightFist, .leftFist: return "Now make a fist with your \(hand) hand, thumb folded over."
      case .practice: return "Practise with your LEFT hand: show the number of fingers below until its ring fills. Count however you like — thumb first or index first."
      case .done: return "Done. Left hand plays chords, right hand sets effects."
      }
    }
  }

  private struct Sample {
    var fingers: [Float]
    var extensionRatio: Float
    var thumb: ThumbShape
    var palmArea: Float
    var palmWidth: Float
    var scale: Float
    var chirality: ObliqueCore.Chirality
  }

  private static let samplesNeeded = 36
  private static let practiceHold = 0.4

  @State private var step = Step.rightOpen
  @State private var samples: [Sample] = []
  @State private var live: Float?
  @State private var result: [HandSide: HandCalibration] = [:]
  @State private var invert = false
  @State private var practiceTarget = 1
  @State private var practiceSince: Date?

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Text("CALIBRATE HANDS").font(Theme.label).tracking(2).foregroundStyle(Theme.dim)
        Spacer()
        Text("\(min(step.rawValue + 1, 7)) / 7").font(Theme.value).foregroundStyle(Theme.faint)
      }
      Text(step.instruction)
        .font(.system(size: 17, weight: .regular))
        .fixedSize(horizontal: false, vertical: true)
      switch step {
      case .practice: practice
      case .done: EmptyView()
      default: measuring
      }
      HStack {
        Button("Cancel") { dismiss() }
        Spacer()
        switch step {
        case .done:
          Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
        case .practice:
          Button("Skip practice") { step = .done }
        default:
          Button("Skip step") { advance(keeping: false) }
        }
      }
      .buttonStyle(ChipButtonStyle())
    }
    .padding(26)
    .frame(width: 480)
    .background(Theme.panel)
    .foregroundStyle(Theme.text)
    .task {
      result = model.settings.hands.calibration
      invert = model.settings.hands.invertChirality
      while !Task.isCancelled {
        tick()
        try? await Task.sleep(for: .milliseconds(33))
      }
    }
  }

  private var measuring: some View {
    VStack(alignment: .leading, spacing: 8) {
      ProgressView(value: Double(samples.count), total: Double(Self.samplesNeeded))
        .tint(Theme.color(step.side))
      Text(live.map { String(format: "finger extension %.2f", $0) } ?? "show one hand, fully in view")
        .font(Theme.value)
        .foregroundStyle(Theme.dim)
    }
  }

  private var practice: some View {
    let reading = model.hands[.left]
    let held = practiceSince.map { min(Date().timeIntervalSince($0) / Self.practiceHold, 1) } ?? 0
    return VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 14) {
        ForEach(1...5, id: \.self) { count in
          HoldRing(
            label: "\(count)",
            progress: count < practiceTarget ? 1 : count == practiceTarget ? Float(held) : 0,
            color: count < practiceTarget ? Theme.right : Theme.left,
            size: 40
          )
        }
      }
      if let reading {
        FingerBadge(reading: reading)
      } else {
        Text("raise your left hand above the line").font(.system(size: 12)).foregroundStyle(Theme.dim)
      }
    }
  }

  private func tick() {
    switch step {
    case .done: return
    case .practice: tickPractice()
    default: sample()
    }
  }

  private func tickPractice() {
    guard model.hands[.left]?.countCandidate == practiceTarget else {
      practiceSince = nil
      return
    }
    let since = practiceSince ?? Date()
    practiceSince = since
    guard Date().timeIntervalSince(since) >= Self.practiceHold else { return }
    practiceSince = nil
    if practiceTarget == 5 {
      step = .done
    } else {
      practiceTarget += 1
    }
  }

  private func sample() {
    guard model.rawHands.count == 1, let hand = model.rawHands.first else {
      live = nil
      return
    }
    let measurement = HandMeasurement.measure(hand, aspect: model.aspect)
    guard measurement.keyConfidence > 0.5 else {
      live = nil
      return
    }
    live = measurement.extensionRatio
    samples.append(Sample(
      fingers: measurement.fingerExtensions,
      extensionRatio: measurement.extensionRatio,
      thumb: measurement.thumb,
      palmArea: measurement.signedPalmArea,
      palmWidth: measurement.palmWidthRatio,
      scale: measurement.handScale,
      chirality: hand.chirality
    ))
    if samples.count >= Self.samplesNeeded { advance(keeping: true) }
  }

  private func advance(keeping: Bool) {
    if keeping { store() }
    samples.removeAll()
    let next = Step(rawValue: step.rawValue + 1) ?? .done
    if next == .practice {
      model.applyCalibration(result, invertChirality: invert)
    }
    step = next
  }

  private func store() {
    var calibration = result[step.side] ?? HandCalibration()
    let fingers = (0..<4).map { index in median(samples.map { $0.fingers[index] }) }
    let thumb = ThumbShape(
      spread: median(samples.map(\.thumb.spread)),
      bend: median(samples.map(\.thumb.bend)),
      clearance: median(samples.map(\.thumb.clearance))
    )
    let ratio = median(samples.map(\.extensionRatio))
    switch step {
    case .rightOpen, .leftOpen:
      calibration.openExtension = ratio
      calibration.fingerOpen = fingers
      calibration.thumbOpen = thumb
      calibration.palmSign = median(samples.map(\.palmArea)) >= 0 ? 1 : -1
      calibration.palmWidthRatio = median(samples.map(\.palmWidth))
      calibration.handScale = samples.map(\.scale).max()
      if step == .rightOpen {
        let left = samples.filter { $0.chirality == .left }.count
        let right = samples.filter { $0.chirality == .right }.count
        invert = left > right
      }
    case .rightRelaxed, .leftRelaxed:
      calibration.relaxedExtension = ratio
    case .rightFist, .leftFist:
      calibration.fistExtension = ratio
      calibration.fingerFist = fingers
      calibration.thumbFist = thumb
    default:
      break
    }
    guard calibration.openExtension - calibration.fistExtension > 0.2 else { return }
    calibration.relaxedExtension = min(max(calibration.relaxedExtension, calibration.fistExtension + 0.05), calibration.openExtension - 0.05)
    result[step.side] = calibration
  }

  private func median(_ values: [Float]) -> Float {
    guard !values.isEmpty else { return 0 }
    return values.sorted()[values.count / 2]
  }
}
