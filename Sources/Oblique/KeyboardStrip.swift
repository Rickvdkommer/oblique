import SwiftUI

struct KeyboardStrip: View {
  let model: AppModel

  var body: some View {
    HStack(spacing: 14) {
      holdButton
      PianoKeys(start: model.noteWindowStart, model: model)
      VStack(alignment: .trailing, spacing: 8) {
        Text("\(model.voices) voices")
          .font(Theme.value)
          .foregroundStyle(Theme.dim)
        OutputMeter(model: model)
        Button("Panic") { model.panic() }
          .buttonStyle(ChipButtonStyle())
          .help("Esc — stops every note and clears effect tails")
      }
      .frame(width: 92)
    }
    .padding(12)
    .panelStyle()
  }

  private var holdButton: some View {
    let latched = model.notes.hasLatch
    return Button { model.holdTap() } label: {
      VStack(spacing: 6) {
        Text("HOLD").font(Theme.big).tracking(3)
        Text(holdHint(latched: latched))
          .font(.system(size: 10))
          .opacity(0.7)
      }
      .frame(width: 118, height: 56)
      .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(latched ? Theme.hold.opacity(0.2) : Theme.raised))
      .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(latched ? Theme.hold.opacity(0.7) : Theme.stroke))
      .foregroundStyle(latched ? Theme.hold : Theme.text)
    }
    .buttonStyle(.plain)
    .help("Tab or the S button on the SE25")
  }

  private func holdHint(latched: Bool) -> String {
    let button = model.usingComputerKeyboard ? "Tab" : "S"
    return latched ? "tap \(button) to release" : "hold keys + tap \(button)"
  }
}

struct PianoKeys: View {
  let start: Int
  let model: AppModel

  private static let blackOffsets: Set<Int> = [1, 3, 6, 8, 10]
  /// Four octaves: the left hand's bass and voicing, Sparkle's range and the typing keys.
  static let span = 48

  var body: some View {
    GeometryReader { proxy in
      let notes = Array(start...min(start + Self.span, 127))
      let whites = notes.filter { !Self.blackOffsets.contains($0 % 12) }
      let whiteWidth = proxy.size.width / CGFloat(whites.count)
      let height = proxy.size.height
      ZStack(alignment: .topLeading) {
        ForEach(Array(whites.enumerated()), id: \.element) { index, note in
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(fill(note, black: false))
            .overlay(alignment: .bottom) {
              VStack(spacing: 3) {
                if let letter = letter(note) {
                  Text(letter)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.black.opacity(0.6))
                }
                if note % 12 == 0 {
                  Text(Format.noteName(note))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.black.opacity(0.4))
                }
              }
              .padding(.bottom, 5)
            }
            .frame(width: whiteWidth - 2, height: height)
            .offset(x: CGFloat(index) * whiteWidth)
        }
        ForEach(notes.filter { Self.blackOffsets.contains($0 % 12) }, id: \.self) { note in
          let whitesBefore = whites.filter { $0 < note }.count
          RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(fill(note, black: true))
            .overlay(alignment: .bottom) {
              if let letter = letter(note) {
                Text(letter)
                  .font(.system(size: 11, weight: .semibold, design: .rounded))
                  .foregroundStyle(.white.opacity(0.7))
                  .padding(.bottom, 5)
              }
            }
            .frame(width: whiteWidth * 0.62, height: height * 0.6)
            .offset(x: CGFloat(whitesBefore) * whiteWidth - whiteWidth * 0.31 - 1)
        }
      }
    }
  }

  private func letter(_ note: Int) -> String? {
    model.usingComputerKeyboard ? model.typingLabel(for: note) : nil
  }

  private func fill(_ note: Int, black: Bool) -> Color {
    if model.notes.isSparkle(note) { return Theme.sparkle }
    if model.notes.isHeld(note) { return Theme.right }
    if model.notes.isLatched(note) { return Theme.hold }
    return black ? Color(white: 0.13) : Color(white: 0.82)
  }
}

struct OutputMeter: View {
  let model: AppModel

  var body: some View {
    let level = model.output
    HStack(spacing: 6) {
      Circle()
        .fill(level.limiting ? Theme.warning : Theme.faint.opacity(0.4))
        .frame(width: 6, height: 6)
      VStack(spacing: 3) {
        bar(level.left)
        bar(level.right)
      }
      .frame(width: 70)
    }
  }

  private func bar(_ peak: Float) -> some View {
    GeometryReader { proxy in
      let db = 20 * log10(max(peak, 0.0001))
      let t = CGFloat(min(max((db + 48) / 48, 0), 1))
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.raised)
        Capsule()
          .fill(db > -3 ? Theme.warning : Theme.text.opacity(0.6))
          .frame(width: proxy.size.width * t)
      }
    }
    .frame(height: 4)
  }
}
