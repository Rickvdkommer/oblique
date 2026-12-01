import ObliqueCore
import SwiftUI

struct EffectRack: View {
  let model: AppModel

  var body: some View {
    ScrollView {
      RackContent(model: model)
    }
    .scrollIndicators(.never)
    .panelStyle()
  }
}

struct RackContent: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      ChordsSection(model: model)
      EffectsSection(model: model)
      ExtrasSection(model: model)
    }
    .padding(16)
  }
}

struct SectionHeader: View {
  let title: String
  let color: Color
  var detail: String = ""

  var body: some View {
    HStack(spacing: 8) {
      Circle().fill(color).frame(width: 7, height: 7)
      Text(title).font(Theme.label).tracking(2).foregroundStyle(color)
      Spacer()
      Text(detail).font(.system(size: 10.5)).foregroundStyle(Theme.faint)
    }
  }
}

func statusText(_ status: HandStatus?) -> String {
  switch status ?? .notSeen {
  case .notSeen: "not seen"
  case .outsideZone: "below the line"
  case .arming: "arming…"
  case .inControl: "in control"
  case .holding: "resting"
  case .lowConfidence: "low confidence"
  }
}

struct ChordsSection: View {
  let model: AppModel

  var body: some View {
    let key = model.settings.play.key
    let playing = model.hud.chord?.finger
    let suggested = Dictionary(model.suggestions.enumerated().map { ($1.finger, $0) }, uniquingKeysWith: { a, _ in a })
    VStack(alignment: .leading, spacing: 10) {
      SectionHeader(title: "LEFT HAND · CHORDS", color: Theme.left, detail: statusText(model.handStatus[.left]))
      HStack(spacing: 8) {
        Picker("", selection: Binding(get: { key.root }, set: { model.setKey(root: $0) })) {
          ForEach(0..<12, id: \.self) { Text(Key.rootNames[$0]).tag($0) }
        }
        .labelsHidden()
        .frame(width: 70)
        Picker("", selection: Binding(get: { key.scale }, set: { model.setScale($0) })) {
          ForEach(Scale.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        Spacer()
        Button("Stop") { model.stopChord() }
          .buttonStyle(ChipButtonStyle())
          .help("Stops the left hand's chord (same as a held fist)")
      }
      VStack(spacing: 4) {
        ForEach(model.chordsInKey, id: \.finger) { chord in
          HStack(spacing: 10) {
            FingerCountIcon(count: chord.finger, color: Theme.left, lit: playing == chord.finger)
            Text(chord.roman).font(.system(size: 15, weight: .regular, design: .serif)).frame(width: 34, alignment: .leading)
            Text(chord.name).font(.system(size: 12.5))
            Spacer()
            if let rank = suggested[chord.finger] {
              Text(rank == 0 ? "try next" : "fits")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.left.opacity(rank == 0 ? 1 : 0.6))
            }
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(playing == chord.finger ? Theme.left.opacity(0.16) : Color.clear))
          .foregroundStyle(playing == chord.finger ? Theme.text : Theme.dim)
        }
      }
      HStack(spacing: 8) {
        Text("Chords").font(.system(size: 12))
        Spacer()
        Picker("", selection: Binding(get: { model.settings.play.voicing }, set: { model.setVoicing($0) })) {
          ForEach(Voicing.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 140)
      }
      .help("Clear: triads with a moving top note, easy to tell apart · Lush: soft, blended ninth chords")
      HStack(spacing: 8) {
        Text("Sparkle").font(.system(size: 12))
        Spacer()
        Picker("", selection: Binding(get: { model.settings.play.sparkleMode }, set: { model.setSparkleMode($0) })) {
          ForEach(ArpMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .frame(width: 96)
        Picker("", selection: Binding(get: { model.settings.play.sparkleRate }, set: { model.setSparkleRate($0) })) {
          ForEach(ArpRate.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .frame(width: 70)
      }
      .help("Hop: random notes leaping low/high · Up, Down, Up-down, Leap: the chord as a figure")
      RackSlider(model: model, title: "Sparkle range", ref: .synth(.arpRange)) { String(format: "%.0f oct", $0) }
      RackSlider(model: model, title: "Sparkle note length", ref: .synth(.arpGate)) { String(format: "%.2g beats", $0) }
      RackSlider(model: model, title: "Sparkle decay", ref: .synth(.arpDecay)) { String(format: "%.2g s", $0) }
    }
  }
}

/// A small hand of `count` raised fingers, drawn as bars.
struct FingerCountIcon: View {
  let count: Int
  let color: Color
  let lit: Bool

  var body: some View {
    HStack(spacing: 2) {
      ForEach(0..<5, id: \.self) { index in
        Capsule()
          .fill(index < count ? color.opacity(lit ? 1 : 0.6) : Theme.faint.opacity(0.35))
          .frame(width: 3, height: index < count ? 12 : 6)
      }
    }
    .frame(width: 26, height: 14, alignment: .bottom)
  }
}

struct EffectsSection: View {
  let model: AppModel

  var body: some View {
    let hud = model.hud
    VStack(alignment: .leading, spacing: 10) {
      SectionHeader(
        title: "RIGHT HAND · EFFECTS",
        color: Theme.right,
        detail: hud.rightMode == .menu ? "menu open" : statusText(model.handStatus[.right])
      )
      ForEach(HandEffect.allCases, id: \.self) { effect in
        EffectRow(model: model, effect: effect, selected: hud.effect == effect, pickup: hud.effect == effect ? hud.pickup : nil)
      }
      HStack(spacing: 8) {
        Text("Filter sweeps").font(.system(size: 11.5))
        Picker("", selection: Binding(get: { model.settings.play.filterTarget }, set: { model.setFilterTarget($0) })) {
          ForEach(FilterTarget.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
      }
      .help("Whole mix: a DJ low-pass over drums, bass and pads · Pads only: before the echo and reverb")
      Text("Turn your right hand over (back to the camera) for the menu, show 1–5 fingers, turn your palm back.")
        .font(.system(size: 10.5))
        .foregroundStyle(Theme.faint)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct EffectRow: View {
  let model: AppModel
  let effect: HandEffect
  let selected: Bool
  let pickup: PickupDirection?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Button { model.selectEffect(effect) } label: {
          HStack(spacing: 8) {
            Text("\(effect.rawValue)")
              .font(.system(size: 11, weight: .bold, design: .rounded))
              .frame(width: 20, height: 20)
              .background(Circle().fill(Theme.right.opacity(selected ? 0.3 : 0.1)))
              .foregroundStyle(Theme.right)
            Text(effect.title).font(Theme.title)
            Text(effect.blurb).font(.system(size: 10.5)).foregroundStyle(Theme.faint)
          }
        }
        .buttonStyle(.plain)
        .help("Set \(effect.title) with the right hand")
        Spacer()
        if let pickup {
          Image(systemName: pickup == .up ? "arrow.up" : "arrow.down")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Theme.hold)
        }
        Text(EffectFormat.value(effect, model: model)).font(Theme.value).foregroundStyle(Theme.dim)
      }
      MeterSlider(value: model.amount(effect), range: 0...1, logarithmic: false, color: Theme.right.opacity(selected ? 0.9 : 0.45)) {
        model.setAmount(effect, $0)
      }
    }
    .padding(8)
    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Theme.right.opacity(0.08) : Color.clear))
    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(selected ? Theme.right.opacity(0.4) : Color.clear))
  }
}

struct ExtrasSection: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionHeader(title: "SOUND & EXTRAS", color: Theme.dim)
      HStack(spacing: 8) {
        Button { model.toggle(.fx(.reverbFreeze)) } label: {
          Text(model.value(.fx(.reverbFreeze)) > 0.5 ? "Frozen" : "Freeze").frame(maxWidth: .infinity)
        }
        .buttonStyle(ChipButtonStyle(active: model.value(.fx(.reverbFreeze)) > 0.5, tint: Theme.freeze))
        .help("Return · holds whatever is sounding as a drone")
        MomentaryPad(active: model.stutter.phase > 0, color: Theme.left) { pressed in
          model.setValue(.fx(.stutterActive), pressed ? 1 : 0)
        }
      }
      ForEach(Preset.Group.allCases, id: \.self) { group in
        VStack(alignment: .leading, spacing: 6) {
          Text(group.rawValue.uppercased()).font(Theme.label).tracking(1.5).foregroundStyle(Theme.faint)
          FlowRow(spacing: 6) {
            ForEach(Preset.all.filter { $0.group == group }) { preset in
              Button(preset.name) { model.applyPreset(preset) }
                .buttonStyle(ChipButtonStyle(active: model.preset == preset, tint: Theme.hold))
                .help(preset.blurb)
            }
          }
        }
      }
      RackSlider(model: model, title: "Reverb decay", ref: .fx(.reverbDecay)) { String(format: "%.0f s", $0) }
      RackSlider(model: model, title: "Reverb size", ref: .fx(.reverbSize), format: Format.percent)
      RackSlider(model: model, title: "Resonance", ref: model.settings.play.filterTarget == .mix ? .master(.filterResonance) : .fx(.filterResonance), format: Format.percent)
      RackSlider(model: model, title: "Grain size", ref: .fx(.grainSize)) { String(format: "%.0f ms", $0) }
      HStack {
        Text("Echo time").font(.system(size: 12))
        Spacer()
        Picker("", selection: Binding(
          get: { Int(model.value(.fx(.echoDivision))) },
          set: { model.setValue(.fx(.echoDivision), Float($0)) }
        )) {
          ForEach(Format.echoDivisions.indices, id: \.self) { Text(Format.echoDivisions[$0]).tag($0) }
        }
        .labelsHidden()
        .frame(width: 90)
      }
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Text("Echo").font(.system(size: 12))
          Spacer()
          Text(Format.percent(model.echoAmount)).font(Theme.value).foregroundStyle(Theme.dim)
        }
        MeterSlider(value: model.echoAmount, range: 0...1, logarithmic: false, color: Theme.text.opacity(0.6)) {
          model.setEchoAmount($0)
        }
      }
      .help("Tape echo: more repeats and more level")
      HStack {
        Text("Hold button").font(.system(size: 12))
        Spacer()
        Text(model.learningHoldCC ? "press a button…" : "CC \(model.settings.holdCC)\(model.settings.holdCC == 64 ? " · S" : "")")
          .font(Theme.value)
          .foregroundStyle(model.learningHoldCC ? Theme.hold : Theme.dim)
        Button("Learn") { model.startLearningHoldCC() }
          .buttonStyle(ChipButtonStyle(active: model.learningHoldCC, tint: Theme.hold))
      }
      Picker("Hold", selection: Binding(get: { model.settings.holdMode }, set: { model.setHoldMode($0) })) {
        Text("Capture (tap S with keys down)").tag(0)
        Text("Next chord replaces").tag(1)
      }
      .font(.system(size: 11.5))
      RackSlider(model: model, title: "Output", ref: .master(.outputGain)) { String(format: "%+.0f dB", $0) }
    }
  }
}

struct RackSlider: View {
  let model: AppModel
  let title: String
  let ref: ParamRef
  let format: (Float) -> String

  init(model: AppModel, title: String, ref: ParamRef, format: @escaping (Float) -> String) {
    self.model = model
    self.title = title
    self.ref = ref
    self.format = format
  }

  var body: some View {
    let range = model.info(ref)
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(title).font(.system(size: 12))
        Spacer()
        Text(format(model.value(ref))).font(Theme.value).foregroundStyle(Theme.dim)
      }
      MeterSlider(value: model.value(ref), range: range.min...range.max, logarithmic: range.log, color: Theme.text.opacity(0.6)) {
        model.setValue(ref, $0)
      }
    }
  }
}

struct MeterSlider: View {
  let value: Float
  let range: ClosedRange<Float>
  let logarithmic: Bool
  let color: Color
  let onChange: (Float) -> Void

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.raised)
        Capsule()
          .fill(color)
          .frame(width: max(6, width * CGFloat(normalized(value))))
      }
      .frame(height: 8)
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { drag in
          onChange(denormalized(Float(drag.location.x / max(width, 1))))
        }
      )
    }
    .frame(height: 16)
  }

  private func normalized(_ v: Float) -> Float {
    let t: Float
    if logarithmic, range.lowerBound > 0 {
      t = log(max(v, range.lowerBound) / range.lowerBound) / log(range.upperBound / range.lowerBound)
    } else {
      t = (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }
    return min(max(t, 0), 1)
  }

  private func denormalized(_ t: Float) -> Float {
    let t = min(max(t, 0), 1)
    if logarithmic, range.lowerBound > 0 {
      return range.lowerBound * pow(range.upperBound / range.lowerBound, t)
    }
    return range.lowerBound + t * (range.upperBound - range.lowerBound)
  }
}

struct MomentaryPad: View {
  let active: Bool
  let color: Color
  let onPress: (Bool) -> Void
  @State private var pressed = false

  var body: some View {
    Text(active ? "Repeating" : "Hold for stutter")
      .font(.system(size: 11.5, weight: .medium))
      .frame(maxWidth: .infinity)
      .padding(.vertical, 5)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? color.opacity(0.2) : Theme.raised))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(active ? color.opacity(0.55) : Theme.stroke))
      .foregroundStyle(active ? color : Theme.text)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { _ in
            if !pressed {
              pressed = true
              onPress(true)
            }
          }
          .onEnded { _ in
            pressed = false
            onPress(false)
          }
      )
  }
}

/// Wraps chips onto multiple lines.
struct FlowRow: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    var x: CGFloat = 0
    var y: CGFloat = 0
    var line: CGFloat = 0
    for view in subviews {
      let size = view.sizeThatFits(.unspecified)
      if x + size.width > width, x > 0 {
        x = 0
        y += line + spacing
        line = 0
      }
      x += size.width + spacing
      line = max(line, size.height)
    }
    return CGSize(width: width == .infinity ? x : width, height: y + line)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX
    var y = bounds.minY
    var line: CGFloat = 0
    for view in subviews {
      let size = view.sizeThatFits(.unspecified)
      if x + size.width > bounds.maxX, x > bounds.minX {
        x = bounds.minX
        y += line + spacing
        line = 0
      }
      view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      x += size.width + spacing
      line = max(line, size.height)
    }
  }
}
