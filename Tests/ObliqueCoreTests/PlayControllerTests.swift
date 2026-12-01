import Synchronization
import Testing
@testable import ObliqueCore

/// The app's parameter values, as `PlayController.currentValue` reads them.
final class ParameterStore: Sendable {
  private let values = Mutex<[ParamRef: Float]>([:])

  subscript(ref: ParamRef) -> Float {
    get { values.withLock { $0[ref] ?? 0 } }
    set { values.withLock { $0[ref] = newValue } }
  }

  func apply(_ changes: [ParamRef: Float]) {
    values.withLock { $0.merge(changes) { $1 } }
  }
}

/// Drives a controller at 30 fps with hand readings, applying its values like the app does.
final class Stage {
  let store = ParameterStore()
  let controller: PlayController
  private(set) var frame = 0
  private(set) var outputs: [PlayOutput] = []

  init(settings: PlaySettings = PlaySettings()) {
    let store = store
    controller = PlayController(settings: settings) { store[$0] }
  }

  var time: Double { Double(frame) / 30 }
  var last: PlayOutput { outputs.last! }
  var hud: PlayHUD { last.hud }
  var changes: [ChordChange] { outputs.compactMap(\.chord) }

  @discardableResult
  func step(left: HandReading? = nil, right: HandReading? = nil) -> PlayOutput {
    var readings: [HandSide: HandReading] = [:]
    readings[.left] = left
    readings[.right] = right
    let output = controller.update(readings: readings, time: time)
    store.apply(output.values)
    outputs.append(output)
    frame += 1
    return output
  }

  /// Steps until `time` (exclusive), building each frame's readings from the time.
  func run(until end: Double, left: (Double) -> HandReading? = { _ in nil }, right: (Double) -> HandReading? = { _ in nil }) {
    while time < end - 1e-9 {
      step(left: left(time), right: right(time))
    }
  }
}

struct PlayControllerTests {
  /// A left hand armed at `armedAt` and countable from then on, whose winning count is each of
  /// `shows` (count, from time) in turn.
  static func left(_ shows: [(count: Int, from: Double)], armedAt: Double = 0) -> (Double) -> HandReading {
    { time in
      guard time + 1e-9 >= armedAt else { return HandReading(side: .left, status: .arming) }
      let current = shows.last { $0.from <= time + 1e-9 }
      return HandReading(
        side: .left, status: .inControl, fingerCount: current?.count ?? 0, countCandidate: current?.count,
        candidateSince: current?.from, palmFacing: .toward, armedAt: armedAt)
    }
  }

  static func right(
    openness: Float,
    facing: PalmFacing = .toward,
    candidate: Int? = nil,
    since: Double? = nil,
    pre: [HandFeature: Float]? = nil,
    status: HandStatus = .inControl
  ) -> HandReading {
    HandReading(
      side: .right, status: status, features: [.openness: openness], preGestureFeatures: pre,
      fingerCount: candidate, countCandidate: candidate, candidateSince: since, palmFacing: facing, armedAt: 0)
  }

  func chord(_ finger: Int, _ key: Key = Key()) -> Chord {
    var voicer = ChordVoicer()
    return voicer.chord(finger: finger, in: key, voicing: .clear)
  }

  // MARK: Left hand

  @Test func aCountPlaysItsChordOnceHeld() {
    let stage = Stage()
    stage.run(until: 0.99, left: Self.left([(3, 0.5)]))
    #expect(stage.changes.isEmpty)
    #expect(stage.hud.leftCandidate == 3)
    #expect(stage.hud.leftProgress > 0.9 && stage.hud.leftProgress < 1)
    stage.step(left: Self.left([(3, 0.5)])(stage.time))
    #expect(stage.last.chord == .play(chord(3)))
    #expect(stage.hud.chord?.name == "Am")
    #expect(stage.hud.leftProgress == 0)
    stage.run(until: 2, left: Self.left([(3, 0.5), (4, 1.5)]))
    let fourth = stage.outputs.firstIndex { $0.chord.map { if case .play(let c) = $0 { c.finger == 4 } else { false } } ?? false }!
    #expect(abs(Double(fourth) / 30 - 1.75) < 0.02)
    #expect(stage.changes.count == 2)
  }

  @Test func aHeldFistStopsTheChord() {
    let stage = Stage()
    stage.run(until: 2, left: Self.left([(2, 0.5)]))
    #expect(stage.hud.chord?.finger == 2)
    stage.run(until: 2.59, left: Self.left([(2, 0.5), (0, 2)]))
    #expect(stage.changes.count == 1)
    #expect(stage.hud.leftCandidate == 0 && stage.hud.leftProgress > 0.9)
    stage.run(until: 2.62, left: Self.left([(2, 0.5), (0, 2)]))
    #expect(stage.changes.last == .stop)
    #expect(stage.hud.chord == nil)
    stage.run(until: 4, left: Self.left([(2, 0.5), (0, 2)]))
    #expect(stage.changes.count == 2)
  }

  @Test func theChordRingsOnWhenTheHandLeaves() {
    let stage = Stage()
    stage.run(until: 2, left: Self.left([(5, 0.5)]))
    stage.run(until: 5, left: { _ in HandReading(side: .left, status: .holding) })
    #expect(stage.changes == [.play(chord(5))])
    #expect(stage.hud.chord?.finger == 5)
    #expect(stage.hud.leftCandidate == nil)
  }

  @Test func aChordCommittedJustBeforeTheHandLeftIsTakenBack() {
    let stage = Stage()
    stage.run(until: 2, left: Self.left([(3, 0.5)]))
    stage.run(until: 2.3, left: Self.left([(3, 0.5), (1, 2)]))
    #expect(stage.hud.chord?.finger == 1)
    stage.step(left: HandReading(side: .left, status: .outsideZone))
    #expect(stage.last.chord == .play(chord(3)))
    #expect(stage.hud.chord?.finger == 3)
    stage.run(until: 4, left: { _ in HandReading(side: .left, status: .outsideZone) })
    #expect(stage.changes.count == 3)

    let first = Stage()
    first.run(until: 1.1, left: Self.left([(2, 0.5)]))
    first.step(left: HandReading(side: .left, status: .holding))
    #expect(first.changes == [.play(chord(2)), .stop])
    #expect(first.hud.chord == nil)
  }

  @Test func aChordCommittedLongerAgoStaysWhenTheHandLeaves() {
    let stage = Stage()
    stage.run(until: 1.5, left: Self.left([(2, 0.5)]))
    stage.step(left: HandReading(side: .left, status: .outsideZone))
    #expect(stage.last.chord == nil)
    #expect(stage.hud.chord?.finger == 2)
  }

  @Test func whatTheHandArrivesShowingDoesNotPlay() {
    let stage = Stage()
    stage.run(until: 4, left: Self.left([(5, 1.1)], armedAt: 1))
    #expect(stage.changes.isEmpty)
    #expect(stage.hud.leftCandidate == 5 && stage.hud.leftProgress == 0)
    stage.run(until: 4.69, left: Self.left([(5, 1.1), (4, 4.2)], armedAt: 1))
    #expect(stage.changes.isEmpty)
    stage.run(until: 4.72, left: Self.left([(5, 1.1), (4, 4.2)], armedAt: 1))
    #expect(stage.changes == [.play(chord(4))])
    stage.run(until: 5.3, left: Self.left([(5, 1.1), (4, 4.2), (5, 5)], armedAt: 1))
    #expect(stage.changes.count == 2)
    #expect(abs(Double(stage.outputs.lastIndex { $0.chord != nil }!) / 30 - 5.25) < 0.02)
  }

  @Test func aHandStillMovingWhenItArmsCannotPlayItsArrivalPose() {
    let stage = Stage()
    let hand: (Double) -> HandReading = { time in
      let countable = time >= 1.6
      return HandReading(
        side: .left, status: .inControl, fingerCount: countable ? 5 : nil,
        countCandidate: time >= 1.7 ? 5 : nil, candidateSince: time >= 1.7 ? 1.7 : nil, palmFacing: .toward, armedAt: 1)
    }
    stage.run(until: 5, left: hand)
    #expect(stage.changes.isEmpty)
  }

  @Test func reArmingNeverRetriggersThePlayingChord() {
    let stage = Stage()
    stage.run(until: 2, left: Self.left([(3, 0.5)]))
    stage.run(until: 3, left: { _ in HandReading(side: .left, status: .holding) })
    stage.run(until: 6, left: Self.left([(3, 3.4)], armedAt: 3))
    #expect(stage.changes == [.play(chord(3))])
    stage.run(until: 7, left: Self.left([(3, 3.4), (2, 6.2)], armedAt: 3))
    let commit = stage.outputs.lastIndex { $0.chord != nil }!
    #expect(abs(Double(commit) / 30 - 6.7) < 0.02)
  }

  @Test func aStopWithNothingPlayingDoesNothing() {
    let stage = Stage()
    stage.run(until: 3, left: Self.left([(0, 0.5)]))
    #expect(stage.changes.isEmpty)
    #expect(stage.hud.leftProgress == 0)
  }

  @Test func stopChordStopsWhatIsPlaying() {
    let stage = Stage()
    #expect(stage.controller.stopChord() == nil)
    stage.run(until: 2, left: Self.left([(4, 0.5)]))
    #expect(stage.controller.stopChord() == .stop)
    stage.step(left: HandReading(side: .left, status: .holding))
    #expect(stage.last.chord == nil)
    #expect(stage.hud.chord == nil)
    #expect(stage.controller.stopChord() == nil)
  }

  @Test func aKeyChangeRevoicesThePlayingChord() {
    let stage = Stage()
    stage.run(until: 2, left: Self.left([(2, 0.5)]))
    stage.controller.settings.key = Key(root: 2, scale: .dorian)
    stage.step()
    guard case .play(let revoiced) = stage.last.chord else {
      Issue.record("expected the chord to be re-voiced")
      return
    }
    #expect(revoiced.name == "C" && revoiced.degree == 7 && revoiced.finger == 2)
    #expect(stage.hud.chord == revoiced)
    stage.controller.settings.filterTarget = .pads
    stage.step()
    #expect(stage.last.chord == nil)
  }

  // MARK: Right hand

  static let cutoff = Mapping(
    source: .feature(.right, .openness), destination: .master(.filterCutoff), destinationRange: 150...16000, curve: .exponential)
  static let feedback = Mapping(
    source: .feature(.right, .openness), destination: .synth(.unison), destinationRange: 0...1)

  /// Filter followed at openness 0.8, then the palm turns: 0.8 → 0.4 while still reported toward, then away.
  func turnToTheMenu(_ stage: Stage, candidate: Int? = 5) {
    stage.run(until: 1, right: { _ in Self.right(openness: 0.8, candidate: candidate, since: 0) })
    stage.run(until: 1.2, right: { time in Self.right(openness: 0.8 - 2 * Float(time - 1), candidate: candidate, since: 0) })
    stage.step(right: Self.right(openness: 0.4, facing: .away, candidate: candidate, since: 0, pre: [.openness: 0.8]))
  }

  @Test func turningAwayOpensTheMenuWithTheEffectWhereItWasBeforeTheTurn() {
    let stage = Stage()
    stage.step(right: Self.right(openness: 0.8))
    #expect(stage.last.values[.master(.filterCutoff)] == Self.cutoff.value(forSource: 0.8))
    turnToTheMenu(stage)
    #expect(stage.hud.rightMode == .menu)
    #expect(stage.hud.effect == .filter)
    #expect(abs(stage.last.values[.master(.filterCutoff)]! - Self.cutoff.value(forSource: 0.8)) < 0.5)
    stage.run(until: 2.5, right: { _ in Self.right(openness: 0.1, facing: .away, candidate: 5, since: 0) })
    #expect(stage.last.values.isEmpty)
    #expect(abs(stage.store[.master(.filterCutoff)] - Self.cutoff.value(forSource: 0.8)) < 0.5)
  }

  @Test func pickingEchoSetsItWithPickup() {
    let stage = Stage()
    stage.store[.synth(.unison)] = 0.5
    turnToTheMenu(stage)
    let entered = stage.time
    stage.run(until: entered + 0.3, right: { _ in Self.right(openness: 0.3, facing: .away) })
    stage.run(until: entered + 0.74, right: { _ in Self.right(openness: 0.3, facing: .away, candidate: 3, since: entered + 0.3) })
    #expect(stage.hud.menuCandidate == 3)
    #expect(stage.hud.menuChoice == nil)
    #expect(stage.hud.menuProgress > 0.9)
    stage.step(right: Self.right(openness: 0.3, facing: .away, candidate: 3, since: entered + 0.3))
    #expect(stage.hud.menuChoice == .unison)
    #expect(stage.hud.effect == .filter)

    stage.step(right: Self.right(openness: 0.2, facing: .toward, candidate: 3, since: entered + 0.3))
    #expect(stage.hud.rightMode == .set)
    #expect(stage.hud.effect == .unison)
    #expect(stage.hud.menuChoice == nil)
    #expect(stage.hud.pickup == .up)
    #expect(stage.last.values[.synth(.unison)] == 0.5)
    #expect(stage.last.values[.master(.filterCutoff)] == nil)
    stage.step(right: Self.right(openness: 0.4))
    #expect(stage.last.values[.synth(.unison)] == 0.5)
    stage.step(right: Self.right(openness: 0.6))
    #expect(stage.hud.pickup == nil)
    #expect(abs(stage.last.values[.synth(.unison)]! - Self.feedback.value(forSource: 0.6)) < 1e-4)
  }

  @Test func theCountTheHandTurnedWithNeedsTwiceTheHold() {
    let stage = Stage()
    turnToTheMenu(stage, candidate: 5)
    let entered = stage.time
    stage.run(until: entered + 0.85, right: { _ in Self.right(openness: 0.8, facing: .away, candidate: 5, since: 0) })
    #expect(stage.hud.menuChoice == nil)
    #expect(stage.hud.menuProgress > 0.9 && stage.hud.menuProgress < 1)
    stage.run(until: entered + 0.92, right: { _ in Self.right(openness: 0.8, facing: .away, candidate: 5, since: 0) })
    #expect(stage.hud.menuChoice == .grains)
  }

  @Test func anotherCountCanBePickedWhileTheMenuIsOpen() {
    let stage = Stage()
    turnToTheMenu(stage)
    let entered = stage.time
    stage.run(until: entered + 1, right: { _ in Self.right(openness: 0.3, facing: .away, candidate: 3, since: entered) })
    #expect(stage.hud.menuChoice == .unison)
    stage.run(until: entered + 2, right: { _ in Self.right(openness: 0.3, facing: .away, candidate: 2, since: entered + 1) })
    #expect(stage.hud.menuChoice == .space)
    stage.step(right: Self.right(openness: 0.3))
    #expect(stage.hud.effect == .space)
  }

  @Test func turningBackWithoutPickingKeepsTheEffectButNeedsPickup() {
    let stage = Stage()
    turnToTheMenu(stage)
    stage.run(until: stage.time + 0.3, right: { _ in Self.right(openness: 0.3, facing: .away) })
    stage.step(right: Self.right(openness: 0.3))
    #expect(stage.hud.rightMode == .set)
    #expect(stage.hud.effect == .filter)
    #expect(stage.hud.pickup == .up)
    #expect(abs(stage.last.values[.master(.filterCutoff)]! - Self.cutoff.value(forSource: 0.8)) < 0.5)
  }

  @Test func losingTheHandInTheMenuCancelsIt() {
    let stage = Stage()
    turnToTheMenu(stage)
    let entered = stage.time
    stage.run(until: entered + 0.5, right: { _ in Self.right(openness: 0.3, facing: .away, candidate: 3, since: entered) })
    #expect(stage.hud.menuChoice == .unison)
    stage.run(until: entered + 0.7, right: { _ in HandReading(side: .right, status: .holding) })
    #expect(stage.hud.rightMode == .menu)
    stage.run(until: entered + 0.8, right: { _ in HandReading(side: .right, status: .holding) })
    #expect(stage.hud.rightMode == .set)
    #expect(stage.hud.effect == .filter)
  }

  @Test func theMenuGivesUpAfterSixSeconds() {
    let stage = Stage()
    turnToTheMenu(stage)
    let entered = stage.time
    stage.run(until: entered + 5.95, right: { _ in Self.right(openness: 0.3, facing: .away) })
    #expect(stage.hud.rightMode == .menu)
    stage.run(until: entered + 7, right: { _ in Self.right(openness: 0.3, facing: .away) })
    #expect(stage.hud.rightMode == .set)
    #expect(stage.hud.effect == .filter)
    stage.step(right: Self.right(openness: 0.3, facing: .unclear))
    stage.step(right: Self.right(openness: 0.3, facing: .away))
    #expect(stage.hud.rightMode == .menu)
  }

  @Test func aHandOutOfControlNeverOpensTheMenu() {
    let stage = Stage()
    stage.run(until: 1, right: { _ in Self.right(openness: 0.5, facing: .away, status: .arming) })
    #expect(stage.hud.rightMode == .set)
  }

  @Test func selectingAnEffectSetsItFromItsCurrentValue() {
    let stage = Stage()
    stage.store[.synth(.arpDensity)] = 0.7
    stage.step(right: Self.right(openness: 0.2))
    stage.controller.select(.sparkle)
    stage.step(right: Self.right(openness: 0.2))
    #expect(stage.hud.effect == .sparkle)
    #expect(stage.hud.pickup == .up)
    #expect(stage.last.values == [.synth(.arpDensity): 0.7])
    stage.step(right: Self.right(openness: 0.75))
    #expect(abs(stage.last.values[.synth(.arpDensity)]! - 0.75) < 1e-5)
  }

  @Test func selectingInTheMenuLeavesIt() {
    let stage = Stage()
    turnToTheMenu(stage)
    stage.controller.select(.grains)
    stage.step(right: Self.right(openness: 0.3, facing: .away))
    #expect(stage.hud.rightMode == .set)
    #expect(stage.hud.effect == .grains)
  }

  @Test func aSliderMoveWaitsForTheHand() {
    let stage = Stage()
    stage.step(right: Self.right(openness: 0.5))
    stage.controller.override(.master(.filterCutoff), value: 8000)
    stage.step(right: Self.right(openness: 0.5))
    #expect(stage.last.values[.master(.filterCutoff)] == 8000)
    #expect(stage.hud.pickup == .up)
    stage.step(right: Self.right(openness: 1))
    #expect(abs(stage.last.values[.master(.filterCutoff)]! - 16000) < 0.01)
  }

  @Test func unisonSpansNoneToFull() {
    let stage = Stage()
    stage.controller.select(.unison)
    stage.run(until: 0.5, right: { time in Self.right(openness: min(Float(time) * 3, 1)) })
    #expect(abs(stage.last.values[.synth(.unison)]! - 1) < 0.05)
    #expect(stage.hud.effect == .unison)
  }

  @Test func filterTargetMovesTheFilterToThePads() {
    let stage = Stage()
    stage.step(right: Self.right(openness: 1))
    #expect(abs(stage.last.values[.master(.filterCutoff)]! - 16000) < 0.01)
    stage.controller.settings.filterTarget = .pads
    stage.step(right: Self.right(openness: 1))
    #expect(stage.last.values[.master(.filterCutoff)] == nil)
    #expect(abs(stage.last.values[.fx(.filterCutoff)]! - 16000) < 0.01)
  }

  @Test func resetForgetsEverything() {
    let stage = Stage()
    stage.run(until: 2, left: Self.left([(3, 0.5)]))
    turnToTheMenu(stage)
    stage.controller.reset()
    stage.step()
    #expect(stage.hud == PlayHUD())
    stage.step(right: Self.right(openness: 1))
    #expect(abs(stage.last.values[.master(.filterCutoff)]! - 16000) < 0.01)
  }
}
