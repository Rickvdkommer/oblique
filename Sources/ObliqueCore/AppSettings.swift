import Foundation

/// Everything the app remembers between launches. Decoding is lenient: a field missing from an
/// older file takes its default, so an update never throws away the hand calibration.
public struct AppSettings: Codable, Sendable, Equatable {
  /// Settings written before the groove (version 1) played at an ambient 72 BPM.
  public static let currentVersion = 2

  public var version: Int
  public var hands: HandSettings
  public var play: PlaySettings
  public var groove: GrooveSettings
  public var presetName: String
  public var tempo: Float
  public var cameraID: String?
  public var holdMode: Int
  public var holdCC: Int

  public init(
    hands: HandSettings = HandSettings(),
    play: PlaySettings = PlaySettings(),
    groove: GrooveSettings = GrooveSettings(),
    presetName: String = Preset.houseChords.name,
    tempo: Float = 122,
    cameraID: String? = nil,
    holdMode: Int = 0,
    holdCC: Int = 64
  ) {
    version = Self.currentVersion
    self.hands = hands
    self.play = play
    self.groove = groove
    self.presetName = presetName
    self.tempo = tempo
    self.cameraID = cameraID
    self.holdMode = holdMode
    self.holdCC = holdCC
  }

  public init(from decoder: Decoder) throws {
    let defaults = AppSettings()
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
    hands = try c.decodeIfPresent(HandSettings.self, forKey: .hands) ?? defaults.hands
    play = try c.decodeIfPresent(PlaySettings.self, forKey: .play) ?? defaults.play
    groove = try c.decodeIfPresent(GrooveSettings.self, forKey: .groove) ?? defaults.groove
    presetName = try c.decodeIfPresent(String.self, forKey: .presetName) ?? defaults.presetName
    tempo = try c.decodeIfPresent(Float.self, forKey: .tempo) ?? defaults.tempo
    cameraID = try c.decodeIfPresent(String.self, forKey: .cameraID)
    holdMode = try c.decodeIfPresent(Int.self, forKey: .holdMode) ?? defaults.holdMode
    holdCC = try c.decodeIfPresent(Int.self, forKey: .holdCC) ?? defaults.holdCC
    if version < 2 {
      // The groove arrives: house tempo and sound, keeping everything personal.
      tempo = defaults.tempo
      presetName = defaults.presetName
      version = Self.currentVersion
    }
  }

  public static var fileURL: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Oblique", isDirectory: true)
      .appendingPathComponent("settings.json")
  }

  public static func load() -> AppSettings {
    guard let data = try? Data(contentsOf: fileURL),
          let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
    else { return AppSettings() }
    return settings
  }

  public func save() throws {
    let url = Self.fileURL
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(self).write(to: url, options: .atomic)
  }
}
