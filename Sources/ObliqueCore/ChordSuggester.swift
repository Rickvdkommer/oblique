/// A chord worth playing next, as the finger count that plays it.
public struct ChordSuggestion: Equatable, Sendable {
  public var finger: Int
  public var degree: Int
  /// Why: "completes vi–IV–I–V", "resolves", …
  public var reason: String

  public init(finger: Int, degree: Int, reason: String) {
    self.finger = finger
    self.degree = degree
    self.reason = reason
  }
}

/// A well-known loop the recent chords are following.
public struct LoopProgress: Equatable, Sendable {
  /// Roman numerals, e.g. "vi–IV–I–V", starting where the player started it.
  public var name: String
  /// Chords of the loop played so far in this pass (1...4).
  public var position: Int
  public var length: Int

  public init(name: String, position: Int, length: Int) {
    self.name = name
    self.position = position
    self.length = length
  }
}

/// Suggests what to play next from the chords played so far: the next chord of a well-known
/// four-chord loop the history matches (finishing it, or going round again), topped up with
/// chords that fit by harmonic function.
public struct ChordSuggester: Sendable {
  struct Loop {
    let degrees: [Int]
    let weight: Double
  }

  /// Four-chord loops by scale degree; weights favour the house/pop staples.
  static func loops(_ scale: Scale) -> [Loop] {
    switch scale {
    case .major:
      [Loop(degrees: [1, 5, 6, 4], weight: 1.0), Loop(degrees: [6, 4, 1, 5], weight: 1.0),
       Loop(degrees: [1, 6, 4, 5], weight: 0.9), Loop(degrees: [4, 1, 5, 6], weight: 0.8),
       Loop(degrees: [2, 5, 1, 6], weight: 0.7), Loop(degrees: [1, 4, 6, 5], weight: 0.7)]
    case .minor:
      [Loop(degrees: [1, 6, 3, 7], weight: 1.0), Loop(degrees: [1, 7, 6, 7], weight: 0.9),
       Loop(degrees: [1, 4, 6, 7], weight: 0.9), Loop(degrees: [1, 6, 7, 1], weight: 0.7),
       Loop(degrees: [4, 7, 3, 6], weight: 0.7)]
    case .dorian:
      [Loop(degrees: [1, 4, 1, 4], weight: 0.9), Loop(degrees: [1, 7, 4, 1], weight: 0.8),
       Loop(degrees: [1, 3, 4, 7], weight: 0.7)]
    case .lydian:
      [Loop(degrees: [1, 2, 1, 2], weight: 0.9), Loop(degrees: [1, 2, 6, 5], weight: 0.8),
       Loop(degrees: [6, 2, 1, 5], weight: 0.7)]
    case .mixolydian:
      [Loop(degrees: [1, 7, 4, 1], weight: 1.0), Loop(degrees: [1, 7, 6, 4], weight: 0.8),
       Loop(degrees: [4, 7, 1, 1], weight: 0.6)]
    }
  }

  /// Where each degree tends to go when no loop fits (tonic → away, away → home).
  static func moves(from degree: Int) -> [(degree: Int, reason: String)] {
    switch degree {
    case 1: [(4, "lifts"), (6, "darker"), (5, "builds")]
    case 2: [(5, "builds"), (7, "builds"), (4, "lifts")]
    case 3: [(6, "flows"), (4, "lifts"), (7, "builds")]
    case 4: [(5, "builds"), (1, "home"), (7, "lifts")]
    case 5: [(1, "resolves"), (6, "surprise"), (4, "softens")]
    case 6: [(4, "flows"), (3, "lifts"), (7, "builds")]
    case 7: [(1, "resolves"), (3, "lifts"), (6, "flows")]
    default: [(1, "home"), (4, "lifts"), (5, "builds")]
    }
  }

  public static let historyLength = 8

  public private(set) var history: [Int] = []

  public init() {}

  /// Records a chord that was played (repeats of the same chord count once).
  public mutating func played(degree: Int) {
    guard history.last != degree else { return }
    history.append(degree)
    if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
  }

  public mutating func reset() { history = [] }

  /// Up to `count` suggestions for the chord after the last one played, best first, and the loop
  /// being followed if any. Only chords the fingers can play are suggested, never the current one.
  public func suggestions(in key: Key, count: Int = 3) -> (suggestions: [ChordSuggestion], loop: LoopProgress?) {
    let fingers = key.scale.fingerDegrees
    let playable = Set(fingers)
    func finger(_ degree: Int) -> Int? { fingers.firstIndex(of: degree).map { $0 + 1 } }
    let current = history.last

    // Loops (in every rotation) whose opening the history ends with.
    var scored: [(degree: Int, score: Double, reason: String, loop: LoopProgress)] = []
    for loop in Self.loops(key.scale) where Set(loop.degrees).isSubset(of: playable) {
      for rotation in 0..<loop.degrees.count {
        let order = Array(loop.degrees[rotation...] + loop.degrees[..<rotation])
        let name = order.map { Self.numeral($0, key) }.joined(separator: "–")
        guard !history.isEmpty else { continue }
        let matched = (1...min(order.count, history.count)).reversed().first { length in
          Array(history.suffix(length)) == Array(order.prefix(length))
        } ?? 0
        guard matched > 0 else { continue }
        let next = order[matched % order.count]
        guard next != current else { continue }
        let reason = matched == order.count - 1 ? "completes \(name)" : matched == order.count ? "back to the top" : "continues \(name)"
        scored.append((next, Double(matched) * loop.weight, reason, LoopProgress(name: name, position: matched, length: order.count)))
      }
    }
    scored.sort { $0.score > $1.score }

    var result: [ChordSuggestion] = []
    var loop: LoopProgress?
    for candidate in scored where !result.contains(where: { $0.degree == candidate.degree }) {
      guard let f = finger(candidate.degree), result.count < count else { continue }
      if loop == nil { loop = candidate.loop }
      result.append(ChordSuggestion(finger: f, degree: candidate.degree, reason: candidate.reason))
    }
    // Fill up with moves that fit.
    for move in Self.moves(from: current ?? 0) where result.count < count {
      guard move.degree != current, !result.contains(where: { $0.degree == move.degree }), let f = finger(move.degree) else { continue }
      result.append(ChordSuggestion(finger: f, degree: move.degree, reason: move.reason))
    }
    return (result, loop)
  }

  static func numeral(_ degree: Int, _ key: Key) -> String {
    var voicer = ChordVoicer()
    return voicer.chord(degree: degree, in: key, voicing: .clear).roman
  }
}
