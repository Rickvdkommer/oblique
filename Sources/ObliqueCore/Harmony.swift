/// How the left hand's chords are built.
public enum Voicing: String, CaseIterable, Sendable, Codable {
  /// Triads with the root doubled on top of the bass (a dominant chord adds its 7th), and a top
  /// note that moves with every change: chords that are easy to tell apart.
  case clear
  /// Diatonic ninth chords, voice-led so as little as possible moves: soft and blended.
  case lush

  public var title: String {
    switch self {
    case .clear: "Clear"
    case .lush: "Lush"
    }
  }
}

extension Scale {
  /// The scale degree each finger count (1...5) plays: the five chords a style of music leans on
  /// most, never a diminished one. Major: I ii vi IV V; minor: i VI III iv VII.
  public var fingerDegrees: [Int] {
    switch self {
    case .major: [1, 2, 6, 4, 5]
    case .minor: [1, 6, 3, 4, 7]
    case .dorian: [1, 7, 3, 4, 2]
    case .lydian: [1, 2, 6, 3, 5]
    case .mixolydian: [1, 7, 6, 4, 5]
    }
  }
}

/// Diatonic chords on any scale degree, each voiced to move as little as possible from the last.
public struct ChordVoicer: Sendable {
  static let bassOctave = 36
  static let upperRange = 50...76
  static let clearRange = 50...79
  static let minimumSpacing = 2
  /// The first chord leads from here: the tonic ninth's 5th, 9th, 3rd and 7th spread around middle C.
  static let startingVoicing = [55, 62, 64, 71]
  static let numerals = ["I", "II", "III", "IV", "V", "VI", "VII"]

  private var upper: [Int]?

  public init() {}

  public mutating func reset() {
    upper = nil
  }

  /// The chord on scale `degree` (1...7). `finger` is the count that played it (defaults to the degree).
  public mutating func chord(degree: Int, in key: Key, voicing: Voicing = .lush, finger: Int? = nil) -> Chord {
    let steps = key.scale.steps
    let index = (degree - 1) % 7
    /// Semitones from the chord root up to the scale tone `thirds` stacked thirds above it.
    func stacked(_ thirds: Int) -> Int {
      let position = index + 2 * thirds
      return (steps[position % 7] + 12 * (position / 7) - steps[index]) % 12
    }
    let (third, fifth, seventh) = (stacked(1), stacked(2), stacked(3))
    let halfDiminished = third == 3 && fifth == 6
    let numeral = Self.numerals[index]
    let roman = third == 3 ? numeral.lowercased() + (halfDiminished ? "ø" : "") : numeral
    let root = (key.root + steps[index]) % 12

    let quality: String
    let intervals: [Int]
    switch voicing {
    case .lush:
      let flatNinth = stacked(4) == 1
      let top = flatNinth ? stacked(5) : stacked(4)
      quality =
        if halfDiminished { flatNinth ? "ø11" : "ø9" }
        else { (third == 3 ? "m" : "") + (seventh == 11 ? "maj" : "") + (flatNinth ? "7(11)" : "9") }
      intervals = [third, fifth, seventh, top]
    case .clear:
      let dominant = third == 4 && seventh == 10
      quality = halfDiminished ? "ø7" : dominant ? "7" : third == 3 ? "m" : ""
      intervals = halfDiminished || dominant ? [third, fifth, seventh] : [third, fifth]
    }
    let tones = intervals.map { (root + $0) % 12 }
    let voicingNotes: [Int]
    switch voicing {
    case .lush:
      voicingNotes = Self.lead(to: tones, from: upper ?? Self.startingVoicing)
    case .clear:
      // Four upper voices: the root (twice for a plain triad) plus the chord tones.
      let upperTones = tones.count == 2 ? [root, root] + tones : [root] + tones
      voicingNotes = Self.lead(to: upperTones, from: upper ?? Self.startingVoicing, range: Self.clearRange, moveTop: upper != nil)
    }
    upper = voicingNotes
    return Chord(
      degree: index + 1,
      roman: roman,
      name: Key.rootNames[root] + quality,
      notes: [Self.bassOctave + root] + voicingNotes,
      pitchClasses: [root] + tones,
      finger: finger
    )
  }

  /// The chord a finger count plays in `key`.
  public mutating func chord(finger: Int, in key: Key, voicing: Voicing = .lush) -> Chord {
    let degrees = key.scale.fingerDegrees
    return chord(degree: degrees[min(max(finger, 1), degrees.count) - 1], in: key, voicing: voicing, finger: finger)
  }

  /// The placement of `pitchClasses` in the range, adjacent voices at least a whole tone apart,
  /// with the least total movement from `previous` (sorted voices matched in order); ties go to the
  /// placement nearest the starting voicing's register. With `moveTop`, a placement that moves the
  /// top note always wins, so the top of the chord moves like a melody.
  static func lead(to pitchClasses: [Int], from previous: [Int], range: ClosedRange<Int> = upperRange, moveTop: Bool = false) -> [Int] {
    let options = pitchClasses.map { pitchClass in range.filter { $0 % 12 == pitchClass } }
    let centre = startingVoicing.reduce(0, +)
    var best: (voicing: [Int], cost: (Int, Int, Int, Int))?
    func place(_ voice: Int, _ chosen: [Int]) {
      guard voice < options.count else {
        let voicing = chosen.sorted()
        guard zip(voicing.dropFirst(), voicing).allSatisfy({ $0 - $1 >= minimumSpacing }) else { return }
        let movement = zip(voicing, previous).reduce(0) { $0 + abs($1.0 - $1.1) }
        let keepsTop = moveTop && voicing.last == previous.last ? 1 : 0
        let sum = voicing.reduce(0, +)
        let cost = (keepsTop, movement, abs(sum - centre), sum)
        if best.map({ cost < $0.cost }) ?? true {
          best = (voicing, cost)
        }
        return
      }
      for note in options[voice] {
        place(voice + 1, chosen + [note])
      }
    }
    place(0, [])
    return best!.voicing
  }
}
