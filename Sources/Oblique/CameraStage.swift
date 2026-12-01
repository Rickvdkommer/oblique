import AVFoundation
import ObliqueCore
import SwiftUI

/// Maps normalized image coordinates onto a view showing the video aspect-filled.
struct VideoGeometry {
  let size: CGSize
  let aspect: CGFloat

  var videoSize: CGSize {
    let width = max(size.width, size.height * aspect)
    return CGSize(width: width, height: width / aspect)
  }

  var origin: CGPoint {
    CGPoint(x: (size.width - videoSize.width) / 2, y: (size.height - videoSize.height) / 2)
  }

  func point(_ joint: JointPoint) -> CGPoint {
    CGPoint(x: origin.x + CGFloat(joint.x) * videoSize.width, y: origin.y + (1 - CGFloat(joint.y)) * videoSize.height)
  }

  func viewY(_ imageY: Float) -> CGFloat { origin.y + (1 - CGFloat(imageY)) * videoSize.height }
  func imageY(_ viewY: CGFloat) -> Float { Float(1 - (viewY - origin.y) / videoSize.height) }
}

struct CameraStage: View {
  let model: AppModel

  var body: some View {
    GeometryReader { proxy in
      let geometry = VideoGeometry(size: proxy.size, aspect: CGFloat(model.aspect))
      ZStack(alignment: .topLeading) {
        background
        Color.black.opacity(0.32)
        ZoneLineView(model: model, geometry: geometry)
        HandOverlay(readings: model.hands, geometry: geometry)
        HStack(alignment: .top) {
          ChordCard(model: model)
          Spacer(minLength: 16)
          if model.hud.rightMode == .set {
            EffectCard(model: model)
          }
        }
        .padding(16)
        StageIndicators(model: model)
          .frame(maxWidth: .infinity, alignment: .top)
          .padding(.top, 16)
        if model.hud.rightMode == .menu {
          EffectMenu(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 18)
        }
        ForEach(HandSide.allCases, id: \.self) { side in
          if let reading = model.hands[side], !reading.displayJoints.isEmpty {
            FingerBadge(reading: reading)
              .position(badgePosition(reading, geometry: geometry, in: proxy.size))
          }
        }
        warnings
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
          .padding(16)
      }
      .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.stroke))
    }
  }

  @ViewBuilder private var background: some View {
    if let session = model.session, case .running = model.cameraState {
      CameraPreview(session: session.camera.session)
    } else {
      ZStack {
        LinearGradient(colors: [Color(white: 0.09), Color(white: 0.04)], startPoint: .top, endPoint: .bottom)
        cameraMessage
      }
    }
  }

  @ViewBuilder private var cameraMessage: some View {
    switch model.cameraState {
    case .requesting:
      Text("Waiting for camera permission…").foregroundStyle(Theme.dim)
    case .denied:
      VStack(spacing: 12) {
        Text("Camera access is off").font(Theme.title)
        Text("Oblique needs the camera to read your hands. Keys still work.").foregroundStyle(Theme.dim)
        Button("Open Privacy Settings") { model.openCameraPrivacySettings() }
          .buttonStyle(ChipButtonStyle())
      }
    case .failed(let message):
      Text(message).foregroundStyle(Theme.record)
    default:
      EmptyView()
    }
  }

  private var warnings: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(model.cameraWarnings, id: \.self) { warning in
        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
      }
      if case .running = model.cameraState, !model.demo, model.fps < 20, model.fps > 0 {
        Label("Low frame rate — more light in front of you helps", systemImage: "sun.max").foregroundStyle(Theme.warning)
      }
    }
    .font(.system(size: 11.5))
  }

  /// Just below the wrist, so the dots never cover the fingers being counted.
  private func badgePosition(_ reading: HandReading, geometry: VideoGeometry, in size: CGSize) -> CGPoint {
    let wrist = geometry.point(reading.displayJoints[HandJoint.wrist.rawValue])
    return CGPoint(x: min(max(wrist.x, 70), size.width - 70), y: min(max(wrist.y + 34, 40), size.height - 24))
  }
}

struct CameraPreview: NSViewRepresentable {
  let session: AVCaptureSession

  func makeNSView(context: Context) -> PreviewView {
    let view = PreviewView()
    view.previewLayer.session = session
    return view
  }

  func updateNSView(_ view: PreviewView, context: Context) {
    if view.previewLayer.session !== session { view.previewLayer.session = session }
  }

  final class PreviewView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layerUsesCoreImageFilters = true
      previewLayer.videoGravity = .resizeAspectFill
      previewLayer.filters = [CIFilter(name: "CIColorControls", parameters: ["inputSaturation": 0.35])].compactMap { $0 }
      layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
      super.layout()
      previewLayer.frame = bounds
      if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = true
      }
    }
  }
}

struct HandOverlay: View {
  let readings: [HandSide: HandReading]
  let geometry: VideoGeometry

  private static let chains: [[HandJoint]] = [
    [.wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip],
    [.wrist, .indexMCP, .indexPIP, .indexDIP, .indexTip],
    [.middleMCP, .middlePIP, .middleDIP, .middleTip],
    [.ringMCP, .ringPIP, .ringDIP, .ringTip],
    [.wrist, .littleMCP, .littlePIP, .littleDIP, .littleTip],
    [.indexMCP, .middleMCP, .ringMCP, .littleMCP],
  ]

  var body: some View {
    Canvas { context, _ in
      for (side, reading) in readings where !reading.displayJoints.isEmpty {
        let color = Theme.color(side).opacity(Self.opacity(reading.status))
        let points = reading.displayJoints.map(geometry.point)
        for chain in Self.chains {
          var path = Path()
          path.move(to: points[chain[0].rawValue])
          for joint in chain.dropFirst() { path.addLine(to: points[joint.rawValue]) }
          context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        }
        for (index, point) in points.enumerated() {
          let tip = [HandJoint.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip].contains { $0.rawValue == index }
          let radius: CGFloat = tip ? 4.5 : 3
          context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)), with: .color(color))
        }
      }
    }
    .allowsHitTesting(false)
  }

  static func opacity(_ status: HandStatus) -> Double {
    switch status {
    case .inControl: 1
    case .arming: 0.55
    case .lowConfidence: 0.4
    default: 0.28
    }
  }
}

/// Five dots for thumb…little (lit = extended, hollow = curled, grey = unsure) and the count.
struct FingerBadge: View {
  let reading: HandReading

  var body: some View {
    let color = Theme.color(reading.side)
    HStack(spacing: 6) {
      ForEach(Array(reading.digits.enumerated()), id: \.offset) { _, digit in
        Circle()
          .fill(digit == .extended ? color : Color.clear)
          .overlay(Circle().stroke(digit == .unknown ? Theme.faint : color, lineWidth: 1.5))
          .frame(width: 9, height: 9)
      }
      Text(reading.fingerCount.map(String.init) ?? "·")
        .font(.system(size: 14, weight: .semibold, design: .rounded))
        .foregroundStyle(color)
        .frame(minWidth: 12)
      if reading.palmFacing == .away {
        Image(systemName: "hand.raised.slash").font(.system(size: 11)).foregroundStyle(color)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(.black.opacity(0.55), in: Capsule())
    .opacity(reading.status == .inControl || reading.status == .lowConfidence ? 1 : 0.5)
    .allowsHitTesting(false)
  }
}

/// A 0…1 ring around a number: the hold before a count commits.
struct HoldRing: View {
  let label: String
  let progress: Float
  let color: Color
  var size: CGFloat = 34

  var body: some View {
    ZStack {
      Circle().stroke(color.opacity(0.2), lineWidth: 3)
      Circle()
        .trim(from: 0, to: CGFloat(progress))
        .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
        .rotationEffect(.degrees(-90))
      Text(label).font(.system(size: size * 0.42, weight: .semibold, design: .rounded)).foregroundStyle(color)
    }
    .frame(width: size, height: size)
  }
}

/// Left hand: the chord that's playing, big enough to read in the glasses.
struct ChordCard: View {
  let model: AppModel

  var body: some View {
    let hud = model.hud
    let color = Theme.left
    // While a change waits for the bar, the card shows what still sounds.
    let chord = model.clock.nextDegree != nil ? model.soundingChord : hud.chord
    VStack(alignment: .leading, spacing: 6) {
      Text("LEFT HAND · CHORDS").font(Theme.label).tracking(2).foregroundStyle(color.opacity(0.85))
      HStack(alignment: .lastTextBaseline, spacing: 12) {
        Text(chord?.roman ?? "–")
          .font(.system(size: 46, weight: .light, design: .serif))
        VStack(alignment: .leading, spacing: 2) {
          Text(chord?.name ?? "silent").font(.system(size: 19, weight: .medium))
          Text(model.settings.play.key.name).font(.system(size: 11)).foregroundStyle(Theme.dim)
        }
      }
      .foregroundStyle(chord == nil ? Theme.dim : Theme.text)
      if let next = model.clock.nextDegree {
        HStack(spacing: 8) {
          HoldRing(label: model.chord(degree: max(next, 1)).roman, progress: model.clock.nextProgress, color: color, size: 28)
          Text("next: \(model.chordName(next)) · in \(model.clock.beatsUntilNext) \(model.clock.beatsUntilNext == 1 ? "beat" : "beats")")
            .font(.system(size: 12))
            .foregroundStyle(Theme.text.opacity(0.85))
        }
      } else if let candidate = hud.leftCandidate, hud.leftProgress > 0 {
        HStack(spacing: 8) {
          HoldRing(label: candidate == 0 ? "■" : "\(candidate)", progress: hud.leftProgress, color: color, size: 28)
          Text(candidate == 0 ? "stopping…" : "changing to \(model.chordsInKey[min(candidate, 5) - 1].name)…")
            .font(.system(size: 12))
            .foregroundStyle(Theme.dim)
        }
      } else {
        Text(hud.chord == nil ? "show 1–5 fingers" : "fist to stop · drop hand to keep it")
          .font(.system(size: 11.5))
          .foregroundStyle(Theme.faint)
      }
      SuggestionRow(model: model, color: color)
    }
    .padding(14)
    .frame(width: 290, alignment: .leading)
    .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.35)))
    .allowsHitTesting(false)
  }

}

/// What to play next: finger counts with the chord they play, the best one first, and the loop
/// being followed.
struct SuggestionRow: View {
  let model: AppModel
  let color: Color

  var body: some View {
    if !model.suggestions.isEmpty {
      VStack(alignment: .leading, spacing: 7) {
        Rectangle().fill(color.opacity(0.25)).frame(height: 1)
        HStack(spacing: 6) {
          Text("TRY").font(Theme.label).tracking(1.5).foregroundStyle(color.opacity(0.8))
          if let loop = model.loop {
            Text(loop.name).font(.system(size: 11)).foregroundStyle(Theme.dim)
            HStack(spacing: 3) {
              ForEach(0..<loop.length, id: \.self) { index in
                Circle().fill(index < loop.position ? color : color.opacity(0.2)).frame(width: 5, height: 5)
              }
            }
          }
        }
        HStack(spacing: 8) {
          ForEach(Array(model.suggestions.enumerated()), id: \.offset) { index, suggestion in
            chip(suggestion, best: index == 0)
          }
        }
        if let best = model.suggestions.first {
          Text(best.reason).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1)
        }
      }
    }
  }

  private func chip(_ suggestion: ChordSuggestion, best: Bool) -> some View {
    HStack(spacing: 6) {
      Text("\(suggestion.finger)")
        .font(.system(size: best ? 18 : 14, weight: .bold, design: .rounded))
        .frame(width: best ? 28 : 22, height: best ? 28 : 22)
        .background(Circle().fill(color.opacity(best ? 0.35 : 0.15)))
      Text(model.chord(degree: suggestion.degree).name)
        .font(.system(size: best ? 15 : 12, weight: best ? .semibold : .regular))
    }
    .foregroundStyle(best ? Theme.text : Theme.dim)
  }
}

/// Right hand in SET: which effect the hand is setting and how far it's open.
struct EffectCard: View {
  let model: AppModel

  var body: some View {
    let hud = model.hud
    let effect = hud.effect
    let color = Theme.right
    VStack(alignment: .leading, spacing: 8) {
      Text("RIGHT HAND · EFFECT").font(Theme.label).tracking(2).foregroundStyle(color.opacity(0.85))
      HStack(spacing: 10) {
        Text("\(effect.rawValue)")
          .font(.system(size: 15, weight: .bold, design: .rounded))
          .frame(width: 26, height: 26)
          .background(Circle().fill(color.opacity(0.22)))
          .foregroundStyle(color)
        Text(effect.title).font(.system(size: 24, weight: .medium))
        Spacer()
        Text(EffectFormat.value(effect, model: model)).font(Theme.value).foregroundStyle(Theme.dim)
      }
      AmountBar(amount: model.amount(effect), color: color)
      if let pickup = hud.pickup {
        Label(pickup == .up ? "open your hand to grab it" : "close your hand to grab it", systemImage: pickup == .up ? "arrow.up" : "arrow.down")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(Theme.hold)
      } else {
        Text("open ↔ fist sets it · turn hand over for the menu")
          .font(.system(size: 11.5))
          .foregroundStyle(Theme.faint)
      }
    }
    .padding(14)
    .frame(width: 290, alignment: .leading)
    .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.35)))
    .allowsHitTesting(false)
  }
}

struct AmountBar: View {
  let amount: Float
  let color: Color

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.raised)
        Capsule().fill(color.opacity(0.8)).frame(width: max(8, proxy.size.width * CGFloat(amount)))
      }
    }
    .frame(height: 10)
  }
}

/// Right hand in MENU: five big tiles; the counted one fills its ring, the picked one is marked.
struct EffectMenu: View {
  let model: AppModel

  var body: some View {
    let hud = model.hud
    VStack(spacing: 14) {
      HStack(spacing: 12) {
        ForEach(HandEffect.allCases, id: \.self) { effect in
          tile(effect, hud: hud)
        }
      }
      Text(hud.menuChoice.map { "\($0.title) picked — turn your palm back to set it" } ?? "show 1–5 fingers to pick · turn your palm back to cancel")
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(Theme.text.opacity(0.85))
    }
    .padding(20)
    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .allowsHitTesting(false)
  }

  private func tile(_ effect: HandEffect, hud: PlayHUD) -> some View {
    let counted = hud.menuCandidate == effect.rawValue
    let picked = hud.menuChoice == effect
    let current = hud.effect == effect && hud.menuChoice == nil
    let color = picked ? Theme.hold : Theme.right
    return VStack(spacing: 8) {
      ZStack {
        if counted && !picked {
          HoldRing(label: "\(effect.rawValue)", progress: hud.menuProgress, color: color, size: 48)
        } else {
          Text("\(effect.rawValue)")
            .font(.system(size: 22, weight: .semibold, design: .rounded))
            .frame(width: 48, height: 48)
            .background(Circle().fill(color.opacity(picked ? 0.35 : 0.12)))
            .foregroundStyle(color)
        }
      }
      Text(effect.title).font(.system(size: 16, weight: .medium))
      Text(effect.blurb).font(.system(size: 10.5)).foregroundStyle(Theme.dim).lineLimit(1)
    }
    .frame(width: 118, height: 132)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(counted || picked ? color.opacity(0.14) : Theme.panel.opacity(0.7)))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(picked || counted ? color.opacity(0.7) : current ? Theme.right.opacity(0.35) : Theme.stroke, lineWidth: picked ? 2 : 1))
  }
}

enum EffectFormat {
  static func value(_ effect: HandEffect, model: AppModel) -> String {
    switch effect {
    case .filter: Format.hertz(model.value(model.settings.play.filterTarget == .mix ? .master(.filterCutoff) : .fx(.filterCutoff)))
    case .space: Format.percent(model.amount(.space))
    case .unison: Format.percent(model.value(.synth(.unison)))
    case .sparkle: Format.percent(model.value(.synth(.arpDensity)))
    case .grains: Format.percent(model.value(.fx(.grainAmount)))
    }
  }
}

struct ZoneLineView: View {
  let model: AppModel
  let geometry: VideoGeometry
  @State private var dragging = false

  var body: some View {
    let hands = model.settings.hands
    let y = geometry.viewY(hands.zoneLine)
    let band = abs(geometry.viewY(hands.zoneLine + hands.zoneHysteresis) - geometry.viewY(hands.zoneLine - hands.zoneHysteresis))
    ZStack(alignment: .topLeading) {
      Rectangle()
        .fill(Theme.text.opacity(dragging ? 0.08 : 0.04))
        .frame(height: band)
        .offset(y: y - band / 2)
      Path { path in
        path.move(to: CGPoint(x: 0, y: y))
        path.addLine(to: CGPoint(x: geometry.size.width, y: y))
      }
      .stroke(Theme.text.opacity(dragging ? 0.7 : 0.35), style: StrokeStyle(lineWidth: 1, dash: [6, 6]))
      Text("hands above this line play")
        .font(.system(size: 10.5))
        .foregroundStyle(Theme.faint)
        .offset(x: 14, y: y + 6)
      Rectangle()
        .fill(Color.clear)
        .frame(height: 24)
        .contentShape(Rectangle())
        .offset(y: y - 12)
        .gesture(
          DragGesture(minimumDistance: 1)
            .onChanged { value in
              dragging = true
              model.setZoneLine(geometry.imageY(value.location.y), commit: false)
            }
            .onEnded { value in
              dragging = false
              model.setZoneLine(geometry.imageY(value.location.y), commit: true)
            }
        )
        .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
    }
  }
}

struct StageIndicators: View {
  let model: AppModel

  var body: some View {
    HStack(spacing: 8) {
      BeatDots(model: model)
      if model.notes.hasLatch {
        Indicator(text: "HOLD", detail: latchedNames, color: Theme.hold)
      }
      if model.value(.fx(.reverbFreeze)) > 0.5 || model.freezeLevel > 0 {
        Indicator(text: "FREEZE", detail: nil, color: Theme.freeze)
      }
      if model.stutter.phase > 0 {
        Indicator(text: "STUTTER", detail: model.stutter.phase == 1 ? "…" : model.stutter.divisionName, color: Theme.left)
      }
    }
    .allowsHitTesting(false)
  }

  private var latchedNames: String {
    (0..<128).filter(model.notes.isLatched).prefix(6).map(Format.noteName).joined(separator: " ")
  }
}

struct Indicator: View {
  let text: String
  let detail: String?
  let color: Color

  var body: some View {
    HStack(spacing: 8) {
      Text(text).font(Theme.big).tracking(3)
      if let detail { Text(detail).font(Theme.value).opacity(0.8) }
    }
    .foregroundStyle(color)
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(color.opacity(0.45)))
  }
}

struct BeatDots: View {
  let model: AppModel

  var body: some View {
    let beat = model.beat
    HStack(spacing: 7) {
      ForEach(0..<4, id: \.self) { index in
        Circle()
          .fill(index == beat.index ? Theme.text.opacity(0.85 - Double(beat.phase) * 0.5) : Theme.text.opacity(0.15))
          .frame(width: 8, height: 8)
      }
    }
    .padding(10)
    .background(.black.opacity(0.35), in: Capsule())
  }
}
