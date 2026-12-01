import ObliqueCore
import SwiftUI

struct ContentView: View {
  @Bindable var model: AppModel

  var body: some View {
    VStack(spacing: 12) {
      TopBar(model: model)
      HStack(spacing: 12) {
        CameraStage(model: model)
        EffectRack(model: model)
          .frame(width: 330)
      }
      GrooveStrip(model: model)
        .frame(height: 124)
      KeyboardStrip(model: model)
        .frame(height: 84)
    }
    .padding(14)
    .background(Theme.background)
    .foregroundStyle(Theme.text)
    .sheet(isPresented: $model.showCalibration) { CalibrationView(model: model) }
  }
}

struct TopBar: View {
  let model: AppModel

  var body: some View {
    HStack(spacing: 16) {
      Text("OBLIQUE")
        .font(.system(size: 15, weight: .light).width(.expanded))
        .tracking(7)
      StatusPill(color: midiColor, text: midiText)
        .help(model.usingComputerKeyboard
          ? "Mac keyboard: A W S E D F T G Y H U J K O L P ; ' play · Z X octave · C V velocity · Space groove · 1–6 layers · Tab hold · Return freeze · Esc panic"
          : "MIDI input · the Mac keyboard plays too")
      Menu {
        ForEach(model.cameras) { camera in
          Button(camera.name) { model.selectCamera(camera) }
        }
      } label: {
        StatusPill(color: cameraColor, text: cameraText)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .onAppear { model.refreshCameras() }
      if let error = model.audioError {
        StatusPill(color: Theme.record, text: error)
      }
      Spacer()
      keyMenu
      presetMenu
      tempoControl
      Button("Calibrate") { model.showCalibration = true }
        .buttonStyle(ChipButtonStyle())
      recordButton
    }
    .padding(.horizontal, 14)
    .frame(height: 46)
    .panelStyle()
  }

  private var midiColor: Color {
    if model.usingComputerKeyboard { return Theme.hold.opacity(0.7) }
    return model.midiActive ? Theme.hold : Theme.right.opacity(0.8)
  }

  private var midiText: String {
    guard model.usingComputerKeyboard else { return model.midiSources.joined(separator: " · ") }
    return "Mac keyboard · \(Format.noteName((model.typingOctave + 1) * 12)) · velocity \(model.typingVelocity)"
  }

  private var keyMenu: some View {
    let key = model.settings.play.key
    return Menu {
      Section("Key") {
        ForEach(0..<12, id: \.self) { root in
          Button(Key.rootNames[root]) { model.setKey(root: root) }
        }
      }
      Section("Scale") {
        ForEach(Scale.allCases, id: \.self) { scale in
          Button(scale.title) { model.setScale(scale) }
        }
      }
    } label: {
      Text("\(Key.rootNames[key.root]) \(key.scale.title)".uppercased())
        .font(Theme.label)
        .tracking(1.5)
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .help("The key the left hand's chords are in")
  }

  private var cameraColor: Color {
    switch model.cameraState {
    case .running: model.fps >= 20 || model.demo ? Theme.right.opacity(0.8) : Theme.warning
    case .denied, .failed: Theme.record
    default: Theme.faint
    }
  }

  private var cameraText: String {
    switch model.cameraState {
    case .off: "Camera off"
    case .requesting: "Waiting for camera…"
    case .denied: "Camera access off"
    case .failed(let message): message
    case .running(let name): "\(name) · \(Int(model.fps)) fps"
    }
  }

  private var presetMenu: some View {
    Menu {
      ForEach(Preset.all) { preset in
        Button("\(preset.name) — \(preset.blurb)") { model.applyPreset(preset) }
      }
    } label: {
      Text(model.preset.name.uppercased())
        .font(Theme.label)
        .tracking(1.5)
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
  }

  private var tempoControl: some View {
    HStack(spacing: 6) {
      Button { model.applyTempo(model.settings.tempo - 1) } label: { Image(systemName: "minus") }
        .buttonStyle(.plain)
      Text("\(Int(model.settings.tempo)) BPM")
        .font(Theme.value)
        .frame(width: 64)
      Button { model.applyTempo(model.settings.tempo + 1) } label: { Image(systemName: "plus") }
        .buttonStyle(.plain)
    }
    .foregroundStyle(Theme.dim)
  }

  private var recordButton: some View {
    HStack(spacing: 8) {
      if let url = model.lastRecording, !model.isRecording {
        Button { model.revealLastRecording() } label: {
          Text(url.deletingPathExtension().lastPathComponent)
            .font(.system(size: 11))
            .lineLimit(1)
            .foregroundStyle(Theme.dim)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 160)
      }
      Button { model.toggleRecording() } label: {
        HStack(spacing: 7) {
          Circle()
            .fill(model.isRecording ? Theme.record : Theme.record.opacity(0.55))
            .frame(width: 10, height: 10)
          Text(model.isRecording ? Format.duration(model.recordingSeconds) : "REC")
            .font(Theme.value)
        }
      }
      .buttonStyle(ChipButtonStyle(active: model.isRecording, tint: Theme.record))
    }
  }
}

struct StatusPill: View {
  let color: Color
  let text: String

  var body: some View {
    HStack(spacing: 7) {
      Circle().fill(color).frame(width: 7, height: 7)
      Text(text)
        .font(.system(size: 11.5))
        .foregroundStyle(Theme.dim)
        .lineLimit(1)
    }
  }
}

struct ChipButtonStyle: ButtonStyle {
  var active = false
  var tint = Theme.text

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 11.5, weight: .medium))
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(active ? tint.opacity(0.18) : Theme.raised.opacity(configuration.isPressed ? 1.4 : 1))
      )
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(active ? tint.opacity(0.5) : Theme.stroke))
      .foregroundStyle(active ? tint : Theme.text)
      .contentShape(Rectangle())
  }
}
