import AppKit
import SwiftUI

@main
struct ObliqueApp: App {
  @State private var model = AppModel()

  init() {
    let arguments = CommandLine.arguments
    if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
      Snapshot.render(to: URL(fileURLWithPath: arguments[index + 1]))
      exit(0)
    }
    NSApplication.shared.setActivationPolicy(.regular)
  }

  var body: some Scene {
    Window("Oblique", id: "main") {
      ContentView(model: model)
        .frame(minWidth: 1100, minHeight: 720)
        .preferredColorScheme(.dark)
        .task { model.start() }
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1280, height: 800)
  }
}

/// Renders the UI with demo hands to a PNG (`Oblique --snapshot out.png`), for checking
/// layout without a camera or screen-recording permission.
/// Scroll views don't render offscreen, so the rack is written to a second image.
enum Snapshot {
  static func render(to url: URL) {
    let model = AppModel(demo: true)
    write(ContentView(model: model).frame(width: 1280, height: 800), to: url)
    let rack = RackContent(model: model)
      .frame(width: 330)
      .background(Theme.panel)
      .foregroundStyle(Theme.text)
    write(rack, to: url.deletingPathExtension().appendingPathExtension("rack.png"))
  }

  private static func write(_ view: some View, to url: URL) {
    let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
    renderer.scale = 2
    guard let image = renderer.cgImage,
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { return }
    try? data.write(to: url)
  }
}
