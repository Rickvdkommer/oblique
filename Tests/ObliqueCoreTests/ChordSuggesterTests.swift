import ObliqueCore
import Testing

struct ChordSetTests {
  func names(_ key: Key) -> [String] {
    (1...5).map { finger in
      var voicer = ChordVoicer()
      return voicer.chord(finger: finger, in: key, voicing: .clear).name
    }
  }

  @Test func theBestFivePerScale() {
    #expect(names(Key(root: 0, scale: .major)) == ["C", "Dm", "Am", "F", "G7"])
    #expect(names(Key(root: 9, scale: .minor)) == ["Am", "F", "C", "Dm", "G7"])
    #expect(names(Key(root: 2, scale: .dorian)) == ["Dm", "C", "F", "G7", "Em"])
    #expect(names(Key(root: 7, scale: .mixolydian)) == ["G7", "F", "Em", "C", "Dm"])
  }

  @Test(arguments: Scale.allCases)
  func noFingerPlaysADiminishedChord(scale: Scale) {
    for root in 0..<12 {
      for finger in 1...5 {
        var voicer = ChordVoicer()
        let chord = voicer.chord(finger: finger, in: Key(root: root, scale: scale), voicing: .clear)
        #expect(!chord.roman.contains("ø"))
        #expect(chord.finger == finger)
      }
    }
  }

  @Test(arguments: Scale.allCases)
  func clearChordsAreDistinctAndTheTopMoves(scale: Scale) {
    for root in 0..<12 {
      var voicer = ChordVoicer()
      var previous: Chord?
      for finger in [1, 3, 4, 5, 2, 1, 4, 3, 5, 1] {
        let chord = voicer.chord(finger: finger, in: Key(root: root, scale: scale), voicing: .clear)
        let upper = Array(chord.notes.dropFirst())
        #expect(upper.count == 4)
        #expect(upper.allSatisfy { (50...79).contains($0) })
        #expect(zip(upper.dropFirst(), upper).allSatisfy { $0 - $1 >= 2 })
        #expect(Set(upper.map { $0 % 12 }) == Set(chord.pitchClasses))
        if let previous, previous.finger != chord.finger {
          #expect(upper.last != previous.notes.last, "top note should move \(previous.name) \(previous.notes) → \(chord.name) \(chord.notes)")
          #expect(Set(upper).subtracting(previous.notes).count >= 2, "\(previous.name) → \(chord.name)")
        }
        previous = chord
      }
    }
  }
}

struct ChordSuggesterTests {
  let cMajor = Key(root: 0, scale: .major)
  let aMinor = Key(root: 9, scale: .minor)

  func suggest(_ degrees: [Int], _ key: Key) -> (suggestions: [ChordSuggestion], loop: LoopProgress?) {
    var suggester = ChordSuggester()
    degrees.forEach { suggester.played(degree: $0) }
    return suggester.suggestions(in: key)
  }

  @Test func finishesAKnownLoop() {
    let (s, loop) = suggest([1, 5, 6], cMajor)
    #expect(s.first == ChordSuggestion(finger: 4, degree: 4, reason: "completes I–V–vi–IV"))
    #expect(loop == LoopProgress(name: "I–V–vi–IV", position: 3, length: 4))
  }

  @Test func finishesTheMinorHouseLoop() {
    let (s, _) = suggest([1, 6, 3], aMinor)
    #expect(s.first?.degree == 7)
    #expect(s.first?.finger == 5)
    #expect(s.first?.reason == "completes i–VI–III–VII")
  }

  @Test func goesBackToTheTopAfterAWholeLoop() {
    let (s, _) = suggest([6, 4, 1, 5], cMajor)
    #expect(s.first?.degree == 6)
  }

  @Test func withoutHistoryItSuggestsMovesFromHome() {
    let (s, loop) = suggest([], cMajor)
    #expect(s.count == 3)
    #expect(loop == nil)
  }

  @Test(arguments: [[1], [1, 5], [4, 5], [2], [6, 4, 1]])
  func neverSuggestsTheChordPlayingAndOnlyPlayableOnes(history: [Int]) {
    for key in [cMajor, aMinor] {
      let (s, _) = suggest(history, key)
      #expect(!s.isEmpty && s.count <= 3)
      #expect(s.allSatisfy { $0.degree != history.last })
      #expect(s.allSatisfy { key.scale.fingerDegrees[$0.finger - 1] == $0.degree })
      #expect(Set(s.map(\.degree)).count == s.count)
    }
  }

  @Test func repeatsCountOnce() {
    var suggester = ChordSuggester()
    [1, 1, 5, 5, 6].forEach { suggester.played(degree: $0) }
    #expect(suggester.history == [1, 5, 6])
  }
}
