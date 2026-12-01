import Foundation
import ObliqueCore
import Testing

@Suite struct ContractTests {
  @Test func relaxedOpennessSitsBetweenFistAndOpen() {
    let calibration = HandCalibration(fistExtension: 1.0, relaxedExtension: 1.5, openExtension: 2.0)
    #expect(abs(calibration.relaxedOpenness - 0.5) < 0.0001)
  }

  @Test func oldSettingsKeepTheCalibrationAndMoveToHouse() throws {
    var old = AppSettings()
    old.hands.calibration[.left] = HandCalibration(fistExtension: 1.1, relaxedExtension: 1.4, openExtension: 2.2, palmSign: -1)
    old.hands.zoneLine = 0.35
    old.play.key = Key(root: 3, scale: .minor)
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
    // What a version-1 file looks like: no version, no groove, ambient tempo and preset.
    json.removeValue(forKey: "version")
    json.removeValue(forKey: "groove")
    json["tempo"] = 72
    json["presetName"] = "Airports"
    var play = json["play"] as! [String: Any]
    play.removeValue(forKey: "filterTarget")
    play.removeValue(forKey: "sparkleMode")
    play.removeValue(forKey: "sparkleRate")
    json["play"] = play
    let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(decoded.hands.calibration[.left] == old.hands.calibration[.left])
    #expect(decoded.hands.zoneLine == 0.35)
    #expect(decoded.play.key == Key(root: 3, scale: .minor))
    #expect(decoded.tempo == 122)
    #expect(decoded.presetName == Preset.houseChords.name)
    #expect(decoded.version == AppSettings.currentVersion)
    #expect(decoded.groove == GrooveSettings())
    #expect(decoded.play.filterTarget == .mix && decoded.play.sparkleMode == .upDown)
    // A current file round-trips unchanged.
    var current = decoded
    current.tempo = 118
    current.groove.layers[GrooveLayer.perc.rawValue] = true
    #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(current)) == current)
  }

  @Test func paramRefsAreStable() {
    #expect(ParamRef.fx(.filterCutoff) == ParamRef(unit: .fx, address: 0))
    #expect(ParamRef.synth(.holdCC).address == 36)
  }
}
