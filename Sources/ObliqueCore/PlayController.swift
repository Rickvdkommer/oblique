import Foundation

/// The hands as an instrument. The left hand's finger count plays the key's five chords and a
/// held fist stops them; the right hand's openness sets the selected effect, and with its back to
/// the camera its finger count picks another. Not thread-safe: call from one serial queue.
public final class PlayController {
  /// A key change re-voices a playing chord (sent with the next update); the filter target moves the Filter effect between the whole mix and the pads.
  public var settings: PlaySettings {
    didSet {
      if settings.filterTarget != oldValue.filterTarget {
        enable(enabled)
      }
      if settings.key != oldValue.key || settings.voicing != oldValue.voicing, let playing {
        let chord = voicer.chord(finger: playing.finger, in: settings.key, voicing: settings.voicing)
        self.playing = chord
        pending = .play(chord)
      }
    }
  }

  static let chordHold = 0.25
  static let stopHold = 0.6
  static let firstCommitHold = 0.5
  /// After arming, a count has to start winning this long after the hand became countable to be
  /// committed: whatever the hand arrived showing doesn't play.
  static let arrivalSettle = 0.3
  static let exitRewind = 0.35
  static let pickHold = 0.45
  static let entryPickHold = 0.9
  static let menuLossGrace = 0.2
  static let menuTimeout = 6.0
  static let timeTolerance = 1e-3

  private let currentValue: @Sendable (ParamRef) -> Float
  private let engine: MappingEngine
  private var enabled: HandEffect?
  private var states: [UUID: MappingState] = [:]
  private var lastValues: [ParamRef: Float] = [:]

  private var voicer = ChordVoicer()
  private var playing: Chord?
  private var pending: ChordChange?
  private var lastCommit: (time: Double, previous: Chord?, voicer: ChordVoicer)?
  private var leftWasInControl = false
  private var armedAt: Double?
  private var countableSince: Double?
  private var committedSinceArming = false

  private var mode = RightMode.set
  private var effect = HandEffect.filter
  private var menuEnteredAt = 0.0
  private var entryCount = 5
  private var menuChoice: HandEffect?
  private var rightLostSince: Double?
  private var menuLocked = false

  public init(settings: PlaySettings, currentValue: @escaping @Sendable (ParamRef) -> Float) {
    self.settings = settings
    self.currentValue = currentValue
    engine = MappingEngine(mappings: [])
    enable(.filter)
  }

  public func update(readings: [HandSide: HandReading], time: Double) -> PlayOutput {
    var hud = PlayHUD()
    var change = pending
    pending = nil
    if let left = updateLeft(readings[.left], time: time, hud: &hud) {
      change = left
    }
    let values = updateRight(readings[.right], time: time, hud: &hud)
    hud.chord = playing
    return PlayOutput(values: values, chord: change, hud: hud)
  }

  /// A UI slider moved: the hand has to pick the new value up before it moves the parameter again.
  public func override(_ ref: ParamRef, value: Float) {
    engine.override(ref, value: value)
    lastValues[ref] = value
  }

  /// The UI picked an effect: the right hand sets it, from its current value on. An open menu closes
  /// and stays closed until the palm stops facing away.
  public func select(_ effect: HandEffect) {
    menuLocked = true
    leaveMenu(setting: effect)
  }

  /// Stops the playing chord (UI or panic); `.stop` if one was playing.
  public func stopChord() -> ChordChange? {
    pending = nil
    lastCommit = nil
    guard playing != nil else { return nil }
    playing = nil
    return .stop
  }

  public func reset() {
    engine.resetStates()
    states = [:]
    lastValues = [:]
    voicer.reset()
    playing = nil
    pending = nil
    lastCommit = nil
    leftWasInControl = false
    armedAt = nil
    countableSince = nil
    committedSinceArming = false
    mode = .set
    effect = .filter
    menuChoice = nil
    rightLostSince = nil
    menuLocked = false
    enable(.filter)
  }

  // MARK: Left hand

  private func updateLeft(_ reading: HandReading?, time: Double, hud: inout PlayHUD) -> ChordChange? {
    guard let reading, reading.status.isInControl else {
      defer { leftWasInControl = false }
      guard leftWasInControl, let commit = lastCommit, time - commit.time < Self.exitRewind else { return nil }
      lastCommit = nil
      playing = commit.previous
      voicer = commit.voicer
      return commit.previous.map(ChordChange.play) ?? .stop
    }
    leftWasInControl = true
    if reading.armedAt != armedAt {
      armedAt = reading.armedAt
      countableSince = nil
      committedSinceArming = false
    }
    if countableSince == nil && reading.fingerCount != nil {
      countableSince = time
    }
    hud.leftCandidate = reading.countCandidate
    guard let count = reading.countCandidate, let since = reading.candidateSince, count != (playing?.finger ?? 0) else {
      return nil
    }
    var hold = count == 0 ? Self.stopHold : Self.chordHold
    if !committedSinceArming {
      guard let armedAt, let countableSince,
        since + Self.timeTolerance >= max(armedAt, countableSince) + Self.arrivalSettle
      else { return nil }
      hold = max(hold, Self.firstCommitHold)
    }
    let held = time - since
    hud.leftProgress = Float(min(held / hold, 1))
    guard held + Self.timeTolerance >= hold else { return nil }
    hud.leftProgress = 0
    committedSinceArming = true
    lastCommit = (time, playing, voicer)
    playing = count == 0 ? nil : voicer.chord(finger: count, in: settings.key, voicing: settings.voicing)
    return playing.map(ChordChange.play) ?? .stop
  }

  // MARK: Right hand

  private func updateRight(_ reading: HandReading?, time: Double, hud: inout PlayHUD) -> [ParamRef: Float] {
    var values: [ParamRef: Float] = [:]
    let hand = reading.flatMap { $0.status.isInControl ? $0 : nil }
    if hand?.palmFacing != .away {
      menuLocked = false
    }
    switch mode {
    case .set:
      if let hand, hand.palmFacing == .away, !menuLocked {
        values = frozenValues(hand)
        mode = .menu
        menuEnteredAt = time
        entryCount = hand.countCandidate ?? 5
        menuChoice = nil
        rightLostSince = nil
        enable(nil)
      }
    case .menu:
      rightLostSince = hand == nil ? rightLostSince ?? time : nil
      if let lost = rightLostSince, time - lost > Self.menuLossGrace + Self.timeTolerance {
        leaveMenu(setting: effect)
      } else if time - menuEnteredAt + Self.timeTolerance >= Self.menuTimeout {
        menuLocked = hand?.palmFacing == .away
        leaveMenu(setting: effect)
      } else if let hand, hand.palmFacing == .toward {
        leaveMenu(setting: menuChoice ?? effect)
      } else if let hand {
        pick(hand, time: time, hud: &hud)
      }
    }

    let output = engine.update(readings: reading.map { [.right: $0] } ?? [:], time: time)
    states = output.states
    values.merge(output.values) { $1 }
    lastValues.merge(values) { $1 }

    hud.rightMode = mode
    hud.effect = effect
    hud.menuChoice = mode == .menu ? menuChoice : nil
    if case .waitingForPickup(_, _, let direction) = states[Self.id(effect, 0)] {
      hud.pickup = direction
    }
    return values
  }

  private func pick(_ hand: HandReading, time: Double, hud: inout PlayHUD) {
    guard let count = hand.countCandidate, let since = hand.candidateSince, let choice = HandEffect(rawValue: count)
    else { return }
    hud.menuCandidate = count
    guard choice != menuChoice else { return }
    let hold = count == entryCount ? Self.entryPickHold : Self.pickHold
    let held = time - max(since, menuEnteredAt)
    hud.menuProgress = Float(min(held / hold, 1))
    if held + Self.timeTolerance >= hold {
      menuChoice = choice
      hud.menuProgress = 0
    }
  }

  /// Where the selected effect stops while the menu is open: where the hand had it just before the
  /// turn began, if the hand was driving it; otherwise where it is.
  private func frozenValues(_ hand: HandReading) -> [ParamRef: Float] {
    let openness = hand.preGestureFeatures?[.openness]
    var values: [ParamRef: Float] = [:]
    for mapping in engine.mappings where mapping.enabled {
      let driven = states[mapping.id] == .following ? openness.map(mapping.value(forSource:)) : nil
      values[mapping.destination] = driven ?? lastValues[mapping.destination] ?? currentValue(mapping.destination)
    }
    return values
  }

  private func leaveMenu(setting effect: HandEffect) {
    mode = .set
    menuChoice = nil
    rightLostSince = nil
    self.effect = effect
    enable(effect)
    for macro in effect.macros(settings) {
      engine.override(macro.destination, value: currentValue(macro.destination))
    }
  }

  private func enable(_ effect: HandEffect?) {
    enabled = effect
    engine.mappings = HandEffect.allCases.flatMap { candidate in
      candidate.macros(settings).enumerated().map { index, macro in
        Mapping(
          id: Self.id(candidate, index),
          enabled: candidate == effect,
          source: .feature(.right, .openness),
          destination: macro.destination,
          destinationRange: macro.range,
          curve: macro.curve
        )
      }
    }
  }

  static func id(_ effect: HandEffect, _ macro: Int) -> UUID {
    UUID(uuid: (0x0B, 0x11, 0x0C, 0xDE, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, UInt8(effect.rawValue), UInt8(macro)))
  }
}
