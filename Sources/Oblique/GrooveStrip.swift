import ObliqueCore
import SwiftUI

/// The groove, run with the mouse: play/stop, the six layers with their patterns and steps,
/// swing, pump and when chords land. Layer and pattern changes wait for the next bar line.
struct GrooveStrip: View {
  let model: AppModel

  var body: some View {
    HStack(alignment: .center, spacing: 14) {
      TransportButton(model: model)
      VStack(spacing: 3) {
        ForEach(GrooveLayer.allCases, id: \.self) { layer in
          LayerRow(model: model, layer: layer)
        }
      }
      GrooveControls(model: model)
        .frame(width: 262)
    }
    .padding(10)
    .panelStyle()
  }
}

/// ▶ / ■ with the bar and beat while it runs.
struct TransportButton: View {
  let model: AppModel

  var body: some View {
    let clock = model.clock
    let color = Theme.groove
    Button { model.toggleTransport() } label: {
      VStack(spacing: 6) {
        Image(systemName: clock.playing ? "stop.fill" : "play.fill")
          .font(.system(size: 22, weight: .semibold))
        Text(caption(clock)).font(Theme.label).tracking(2)
        HStack(spacing: 5) {
          ForEach(1...4, id: \.self) { beat in
            Circle()
              .fill(clock.running && clock.beatInBar == beat ? color : Theme.text.opacity(0.15))
              .frame(width: 6, height: 6)
          }
        }
      }
      .frame(width: 104, height: 104)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(clock.playing ? color.opacity(0.18) : Theme.raised))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(clock.playing ? color.opacity(0.7) : Theme.stroke))
      .foregroundStyle(clock.playing ? color : Theme.text)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Space · starts on the next beat (that beat is bar 1), stops at the next bar")
  }

  private func caption(_ clock: GrooveClock) -> String {
    if clock.starting { return "NEXT BEAT" }
    if clock.stopping { return "STOPPING" }
    if clock.running { return "BAR \(clock.bar) · \(clock.beatInBar)" }
    return "PLAY"
  }
}

struct LayerRow: View {
  let model: AppModel
  let layer: GrooveLayer

  var body: some View {
    let on = model.settings.groove.isOn(layer)
    let queued = model.isQueued(layer)
    let color = layer == .bass ? Theme.bass : Theme.groove
    let patterns = model.patterns[layer] ?? []
    let selected = model.settings.groove.pattern(layer)
    let steps = patterns.indices.contains(selected) ? patterns[selected].steps : Array(repeating: 0, count: 16)
    HStack(spacing: 8) {
      Button { model.toggleLayer(layer) } label: {
        HStack(spacing: 5) {
          Text("\(layer.rawValue + 1)").font(.system(size: 9, weight: .bold, design: .rounded)).opacity(0.6)
          Text(layer.title.uppercased()).font(Theme.label).tracking(1.2)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .frame(width: 98, height: 16)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(on ? color.opacity(0.22) : Color.clear))
        .overlay(
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .stroke(on || queued ? color.opacity(queued ? 0.9 : 0.5) : Theme.stroke, style: StrokeStyle(lineWidth: 1, dash: queued ? [3, 2] : []))
        )
        .foregroundStyle(on ? color : Theme.dim)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("\(layer.rawValue + 1) · \(on ? "off" : "on") at the next bar")
      Menu {
        ForEach(patterns) { pattern in
          Button(pattern.name) { model.setPattern(layer, pattern.index) }
        }
      } label: {
        Text(patterns.indices.contains(selected) ? patterns[selected].name : "–")
          .font(.system(size: 11))
          .foregroundStyle(on ? Theme.text : Theme.dim)
      }
      .menuStyle(.borderlessButton)
      .frame(width: 118, alignment: .leading)
      StepLights(steps: steps, playhead: model.clock.step, color: color, active: on)
    }
  }
}

/// 16 steps in groups of four; brightness follows velocity, the playhead lights its step.
struct StepLights: View {
  let steps: [Int]
  let playhead: Int?
  let color: Color
  let active: Bool

  var body: some View {
    HStack(spacing: 6) {
      ForEach(0..<4, id: \.self) { group in
        HStack(spacing: 2) {
          ForEach(0..<4, id: \.self) { offset in
            let index = group * 4 + offset
            let velocity = Double(steps.indices.contains(index) ? steps[index] : 0) / 127
            let lit = playhead == index
            RoundedRectangle(cornerRadius: 2, style: .continuous)
              .fill(velocity > 0 ? color.opacity((active ? 0.25 : 0.1) + velocity * (active ? 0.65 : 0.2)) : Theme.raised)
              .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).stroke(lit ? Theme.text.opacity(0.85) : Color.clear, lineWidth: 1.2))
              .frame(height: 14)
          }
        }
      }
    }
    .frame(maxWidth: .infinity)
  }
}

struct GrooveControls: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      control("SWING", Format.percent(model.settings.groove.swing)) {
        MeterSlider(value: model.settings.groove.swing, range: 0.5...0.75, logarithmic: false, color: Theme.groove.opacity(0.7)) {
          model.setSwing($0)
        }
      }
      .help("Pushes the off-beat 16ths of hats, shaker and perc (bass half as much)")
      control("PUMP", String(format: "%.0f dB", model.settings.groove.pump)) {
        MeterSlider(value: model.settings.groove.pump, range: 0...12, logarithmic: false, color: Theme.groove.opacity(0.7)) {
          model.setPump($0)
        }
      }
      .help("How far pads, Sparkle and their tails duck under each kick")
      HStack(spacing: 8) {
        Text("CHORDS").font(Theme.label).tracking(1).lineLimit(1).fixedSize().foregroundStyle(Theme.dim).frame(width: 64, alignment: .leading)
        Picker("", selection: Binding(get: { model.settings.groove.chordTiming }, set: { model.setChordTiming($0) })) {
          ForEach([ChordTiming.bar, .beat, .free], id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
      }
      .help("While the groove plays, a new left-hand chord waits for the next bar or beat")
    }
  }

  private func control(_ title: String, _ value: String, @ViewBuilder slider: () -> some View) -> some View {
    HStack(spacing: 8) {
      Text(title).font(Theme.label).tracking(1.5).foregroundStyle(Theme.dim).frame(width: 64, alignment: .leading)
      slider()
      Text(value).font(Theme.value).foregroundStyle(Theme.dim).frame(width: 46, alignment: .trailing)
    }
  }
}
