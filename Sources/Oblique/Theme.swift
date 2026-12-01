import ObliqueCore
import SwiftUI

enum Theme {
  static let background = Color(red: 0.043, green: 0.043, blue: 0.051)
  static let panel = Color(red: 0.075, green: 0.075, blue: 0.085)
  static let raised = Color(red: 0.11, green: 0.11, blue: 0.125)
  static let stroke = Color.white.opacity(0.09)
  static let text = Color(red: 0.91, green: 0.89, blue: 0.86)
  static let dim = Color(red: 0.91, green: 0.89, blue: 0.86).opacity(0.5)
  static let faint = Color(red: 0.91, green: 0.89, blue: 0.86).opacity(0.28)
  static let left = Color(red: 0.93, green: 0.65, blue: 0.27)
  static let right = Color(red: 0.38, green: 0.80, blue: 0.86)
  static let hold = Color(red: 0.97, green: 0.87, blue: 0.62)
  static let freeze = Color(red: 0.66, green: 0.82, blue: 1.0)
  static let sparkle = Color(red: 0.80, green: 0.68, blue: 1.0)
  static let record = Color(red: 0.95, green: 0.33, blue: 0.30)
  static let warning = Color(red: 0.97, green: 0.62, blue: 0.35)
  static let groove = Color(red: 0.98, green: 0.50, blue: 0.45)
  static let bass = Color(red: 0.56, green: 0.86, blue: 0.56)

  static func color(_ side: HandSide) -> Color { side == .left ? left : right }

  static let label = Font.system(size: 10, weight: .semibold).width(.expanded)
  static let title = Font.system(size: 13, weight: .medium).width(.expanded)
  static let value = Font.system(size: 12, weight: .regular, design: .monospaced)
  static let big = Font.system(size: 15, weight: .semibold).width(.expanded)
}

extension View {
  func panelStyle() -> some View {
    background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.stroke))
  }
}

nonisolated enum Format {
  static func hertz(_ value: Float) -> String {
    value >= 1000 ? String(format: "%.1f kHz", value / 1000) : String(format: "%.0f Hz", value)
  }

  static func percent(_ value: Float) -> String { String(format: "%.0f%%", value * 100) }
  static func decimal(_ value: Float) -> String { String(format: "%.2f", value) }
  static func onOff(_ value: Float) -> String { value > 0.5 ? "ON" : "OFF" }

  static let stutterDivisions = ["1/2", "1/4", "1/8", "1/16", "1/32"]
  static let echoDivisions = ["1/16", "1/8T", "1/8", "1/8.", "1/4T", "1/4", "1/4.", "1/2"]

  static func noteName(_ note: Int) -> String {
    let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
    return "\(names[note % 12])\(note / 12 - 1)"
  }

  static func duration(_ seconds: Int) -> String {
    String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }
}
