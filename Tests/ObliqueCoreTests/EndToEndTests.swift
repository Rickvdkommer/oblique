import Testing
@testable import ObliqueCore

struct EndToEndTests {
  typealias Fingers = SyntheticHand.Fingers

  /// Camera frames → pipeline → controller at 30 fps, with the app's parameter store.
  final class Performance {
    let pipeline: HandPipeline
    let store = ParameterStore()
    let controller: PlayController
    private(set) var frame = 0
    private(set) var readings: [[HandSide: HandReading]] = []
    private(set) var outputs: [PlayOutput] = []

    init(hands: HandSettings = HandSettings(), play: PlaySettings = PlaySettings()) {
      pipeline = HandPipeline(settings: hands)
      let store = store
      controller = PlayController(settings: play) { store[$0] }
    }

    var time: Double { Double(frame) / 30 }
    var hud: PlayHUD { outputs.last!.hud }
    var changes: [ChordChange] { outputs.compactMap(\.chord) }
    var degrees: [Int] { changes.map { if case .play(let chord) = $0 { chord.finger } else { 0 } } }

    func play(_ frames: Int, _ hands: (Int) -> [RawHand]) {
      for index in 0..<frames {
        let reading = pipeline.process(HandFrame(timestamp: time, aspect: wideAspect, hands: hands(index)))
        let output = controller.update(readings: reading, time: time)
        store.apply(output.values)
        readings.append(reading)
        outputs.append(output)
        frame += 1
      }
    }

    func play(_ frames: Int, _ hands: [RawHand]) {
      play(frames) { _ in hands }
    }
  }

  let leftY = palmY(height: 0.45)
  let rightY = palmY(height: 0.5)

  func left(_ fingers: Fingers, y: Float? = nil) -> RawHand {
    hand(fingers, .left, y: y ?? leftY)
  }

  @Test func theLeftHandPlaysChords() {
    let show = Performance()
    show.play(60, [left(.open)])
    #expect(show.readings.last![.left]!.countCandidate == 5)
    #expect(show.changes.isEmpty)
    show.play(40, [left(.indexFirst(3))])
    #expect(show.hud.chord?.name == "Am")
    show.play(40, [left(.thumbFirst(2))])
    #expect(show.hud.chord?.name == "Dm")
    show.play(40, [left(.fist)])
    #expect(show.hud.chord == nil)
    show.play(40, [left(.indexFirst(4))])
    #expect(show.hud.chord?.name == "F")
    show.play(40, [left(.relaxed)])
    show.play(12) { index in [left(.relaxed, y: leftY - 0.05 * Float(index + 1))] }
    show.play(30, [])
    #expect(show.readings.last![.left]!.status == .holding)
    #expect(show.degrees == [3, 2, 0, 4])
    #expect(show.hud.chord?.name == "F")
  }

  @Test func chordChangesTakeAboutHalfASecond() {
    let show = Performance()
    show.play(45, [left(.fist)])
    show.play(40, [left(.indexFirst(1))])
    let formed = 45
    let first = show.outputs.firstIndex { $0.chord != nil }!
    #expect((first - formed) * 1000 / 30 <= 900)
    show.play(40, [left(.indexFirst(2))])
    let second = show.outputs.lastIndex { $0.chord != nil }!
    #expect((second - 85) * 1000 / 30 <= 650)
    #expect(show.degrees == [1, 2])
  }

  @Test(arguments: [0.45, 0.6, 0.85] as [Float])
  func anOpenHandArrivingFastDoesNotPlayChordFive(stopAt height: Float) {
    let show = Performance()
    let target = palmY(height: height)
    let start: Float = 0.05
    let frames = Int(((target - start) * 30).rounded(.up))
    show.play(frames) { index in [left(.open, y: min(start + Float(index) / 30, target))] }
    show.play(120, [left(.open, y: target)])
    #expect(show.readings.last![.left]!.countCandidate == 5)
    #expect(show.changes.isEmpty)
  }

  @Test(arguments: [false, true])
  func fingersRisingOneByOneOnlyPlayTheCountTheyEndOn(thumbFirst: Bool) {
    let show = Performance()
    let start = thumbFirst ? Fingers.thumbFirst(1) : .indexFirst(1)
    let end = thumbFirst ? Fingers.thumbFirst(4) : .indexFirst(4)
    let rising = thumbFirst ? [0, 1, 2] : [1, 2, 3]
    show.play(45, [left(.fist)])
    show.play(45, [left(start)])
    #expect(show.degrees == [1])
    show.play(20) { frame in
      var shape = start
      for (order, finger) in rising.enumerated() {
        let progress = (Float(frame) / 30 - 0.08 * Float(order)) / 0.1
        shape.curl[finger] = 1 + (end.curl[finger] - 1) * progress.clamped()
      }
      return [left(shape)]
    }
    show.play(40, [left(end)])
    #expect(show.degrees == [1, 4])
  }

  @Test func aRelaxedHandNeverPlays() {
    let show = Performance()
    show.play(120, [left(.relaxed)])
    #expect(show.changes.isEmpty)
    #expect(show.outputs.allSatisfy { $0.hud.leftCandidate == nil })
  }

  @Test func theRightHandPicksEchoFromTheMenuAndPicksItUp() {
    let show = Performance()
    show.store[.synth(.unison)] = 0.6
    func right(_ fingers: Fingers, yaw degrees: Float = 0) -> RawHand {
      hand(fingers, .right, y: rightY, yaw: radians(degrees), chirality: abs(degrees) > 90 ? .left : .right)
    }
    show.play(30, [right(.open)])
    #expect(show.hud.effect == .filter)
    #expect(show.store[.master(.filterCutoff)] > 15000)
    show.play(30, [right(.relaxed)])
    let relaxedCutoff = show.store[.master(.filterCutoff)]
    #expect((1000...2500).contains(relaxedCutoff))

    show.play(15) { index in [right(.relaxed, yaw: 180 * Float(index + 1) / 15)] }
    show.play(10, [right(.relaxed, yaw: 180)])
    #expect(show.hud.rightMode == .menu)
    #expect(abs(show.store[.master(.filterCutoff)] - relaxedCutoff) / relaxedCutoff < 0.1)
    show.play(30, [right(.indexFirst(3), yaw: 180)])
    #expect(show.hud.menuChoice == .unison)
    show.play(10, [right(.fist, yaw: 180)])
    #expect(show.hud.menuChoice == .unison)
    #expect(show.hud.rightMode == .menu)

    show.play(15) { index in [right(.fist, yaw: 180 - 180 * Float(index + 1) / 15)] }
    #expect(show.hud.rightMode == .set)
    #expect(show.hud.effect == .unison)
    #expect(show.hud.pickup == .up)
    #expect(show.store[.synth(.unison)] == 0.6)
    #expect(abs(show.store[.master(.filterCutoff)] - relaxedCutoff) / relaxedCutoff < 0.1)
    show.play(20, [right(.open)])
    #expect(show.hud.pickup == nil)
    #expect(abs(show.store[.synth(.unison)] - 1) < 0.02)
    #expect(show.readings.allSatisfy { $0[.left]!.status == .notSeen })
  }

  @Test func bothHandsPlayAtOnce() {
    let show = Performance()
    func right(_ fingers: Fingers, yaw degrees: Float = 0) -> RawHand {
      hand(fingers, .right, y: rightY, yaw: radians(degrees), chirality: abs(degrees) > 90 ? .left : .right)
    }
    show.play(45, [left(.fist), right(.open)])
    show.play(40, [left(.thumbFirst(5)), right(.open)])
    #expect(show.hud.chord?.name == "G7")
    show.play(15) { index in [left(.thumbFirst(5)), right(.open, yaw: 180 * Float(index + 1) / 15)] }
    show.play(40, [left(.thumbFirst(1)), right(.indexFirst(2), yaw: 180)])
    #expect(show.hud.rightMode == .menu)
    #expect(show.hud.menuChoice == .space)
    #expect(show.hud.chord?.name == "C")
    show.play(15) { index in [left(.thumbFirst(1)), right(.open, yaw: 180 - 180 * Float(index + 1) / 15)] }
    #expect(show.hud.effect == .space)
    #expect(show.degrees == [5, 1])
  }
}
