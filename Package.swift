// swift-tools-version: 6.2
import PackageDescription

let realtimeC: [CSetting] = [
  .unsafeFlags(["-O2"], .when(configuration: .debug)),
  .unsafeFlags(["-Werror=function-effects"]),
]

let package = Package(
  name: "Oblique",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "Oblique", targets: ["Oblique"]),
    .executable(name: "oblique-render", targets: ["oblique-render"]),
  ],
  targets: [
    .target(name: "ObliqueDSP", cSettings: realtimeC),
    .target(
      name: "ObliqueAUBridge",
      dependencies: ["ObliqueDSP"],
      cSettings: realtimeC,
      linkerSettings: [
        .linkedFramework("AudioToolbox"),
        .linkedFramework("AVFAudio"),
        .linkedFramework("CoreAudio"),
        .linkedFramework("CoreMIDI"),
      ]
    ),
    .target(name: "ObliqueCore"),
    .target(name: "ObliqueAudio", dependencies: ["ObliqueDSP", "ObliqueAUBridge", "ObliqueCore"]),
    .target(name: "ObliqueHands", dependencies: ["ObliqueCore"]),
    .executableTarget(
      name: "Oblique",
      dependencies: ["ObliqueAudio", "ObliqueHands", "ObliqueCore"],
      swiftSettings: [.defaultIsolation(MainActor.self)]
    ),
    .executableTarget(name: "oblique-render", dependencies: ["ObliqueDSP"]),
    .testTarget(name: "ObliqueCoreTests", dependencies: ["ObliqueCore"]),
    .testTarget(name: "ObliqueDSPTests", dependencies: ["ObliqueDSP"]),
    .testTarget(name: "ObliqueAudioTests", dependencies: ["ObliqueAudio", "ObliqueDSP", "ObliqueCore"]),
  ]
)
