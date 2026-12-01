import ObliqueCore
import Testing

struct HarmonyTests {
  func chords(_ key: Key) -> [Chord] {
    (1...5).map { degree in
      var voicer = ChordVoicer()
      return voicer.chord(degree: degree, in: key)
    }
  }

  func movement(_ a: Chord, _ b: Chord) -> Int {
    zip(a.notes.dropFirst(), b.notes.dropFirst()).reduce(0) { $0 + abs($1.0 - $1.1) }
  }

  @Test func cMajor() {
    let table = chords(Key(root: 0, scale: .major))
    #expect(table.map(\.name) == ["Cmaj9", "Dm9", "Em7(11)", "Fmaj9", "G9"])
    #expect(table.map(\.roman) == ["I", "ii", "iii", "IV", "V"])
    #expect(table.map(\.pitchClasses) == [[0, 4, 7, 11, 2], [2, 5, 9, 0, 4], [4, 7, 11, 2, 9], [5, 9, 0, 4, 7], [7, 11, 2, 5, 9]])
    #expect(table.map(\.degree) == [1, 2, 3, 4, 5])
  }

  @Test(arguments: [
    (Key(root: 9, scale: .minor), ["Am9", "Bø11", "Cmaj9", "Dm9", "Em7(11)"], ["i", "iiø", "III", "iv", "v"]),
    (Key(root: 2, scale: .dorian), ["Dm9", "Em7(11)", "Fmaj9", "G9", "Am9"], ["i", "ii", "III", "IV", "v"]),
    (Key(root: 5, scale: .lydian), ["Fmaj9", "G9", "Am9", "Bø11", "Cmaj9"], ["I", "II", "iii", "ivø", "V"]),
    (Key(root: 7, scale: .mixolydian), ["G9", "Am9", "Bø11", "Cmaj9", "Dm9"], ["I", "ii", "iiiø", "IV", "v"]),
    (Key(root: 3, scale: .major), ["E♭maj9", "Fm9", "Gm7(11)", "A♭maj9", "B♭9"], ["I", "ii", "iii", "IV", "V"]),
  ])
  func modes(key: Key, names: [String], numerals: [String]) {
    let table = chords(key)
    #expect(table.map(\.name) == names)
    #expect(table.map(\.roman) == numerals)
  }

  @Test func halfDiminishedKeepsItsFlatFifthAndTakesTheEleventh() {
    let chord = chords(Key(root: 9, scale: .minor))[1]
    #expect(chord.pitchClasses == [11, 2, 5, 9, 4])
  }

  @Test(arguments: Scale.allCases)
  func voicingsStayInRangeAndSpaced(scale: Scale) {
    for root in 0..<12 {
      var voicer = ChordVoicer()
      for degree in [1, 4, 5, 2, 3, 1, 5, 3, 4, 2, 1] {
        let chord = voicer.chord(degree: degree, in: Key(root: root, scale: scale))
        #expect(chord.notes.count == 5)
        #expect((36...47).contains(chord.notes[0]))
        #expect(chord.notes[0] % 12 == chord.pitchClasses[0])
        let upper = Array(chord.notes.dropFirst())
        #expect(upper.allSatisfy { (50...76).contains($0) })
        #expect(zip(upper.dropFirst(), upper).allSatisfy { $0 - $1 >= 2 })
        #expect(Set(upper.map { $0 % 12 }) == Set(chord.pitchClasses.dropFirst()))
      }
    }
  }

  @Test func theFirstChordSpreadsAroundMiddleC() {
    var voicer = ChordVoicer()
    let tonic = voicer.chord(degree: 1, in: Key())
    #expect(tonic.notes == [36, 55, 62, 64, 71])
  }

  @Test func voiceLeadingMovesLittle() {
    var voicer = ChordVoicer()
    let progression = [1, 4, 5, 1].map { voicer.chord(degree: $0, in: Key()) }
    for (a, b) in zip(progression, progression.dropFirst()) {
      #expect(movement(a, b) <= 8, "\(a.name) → \(b.name): \(a.notes) → \(b.notes)")
    }
    #expect(progression[3].notes.dropFirst().allSatisfy { (50...76).contains($0) })
  }

  @Test func resetStartsFromTheOpeningSpreadAgain() {
    var voicer = ChordVoicer()
    let first = voicer.chord(degree: 1, in: Key())
    _ = voicer.chord(degree: 5, in: Key())
    _ = voicer.chord(degree: 2, in: Key())
    voicer.reset()
    #expect(voicer.chord(degree: 1, in: Key()) == first)
  }

  @Test func aKeyChangeRevoicesSmoothly() {
    var voicer = ChordVoicer()
    let c = voicer.chord(degree: 1, in: Key(root: 0, scale: .major))
    let d = voicer.chord(degree: 1, in: Key(root: 2, scale: .major))
    #expect(d.name == "Dmaj9")
    #expect(d.notes[0] == 38)
    #expect(movement(c, d) <= 8)
  }
}
