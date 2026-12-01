import ObliqueDSP
import Testing

/// Drives a transport the way the master render block does: one cycle per block, with the
/// host's sample time.
private final class TransportHarness {
  let transport = ob_transport_create()!
  var sampleTime: Double = 0

  init(rate: Double = 48000, tempo: Float = 120) {
    ob_transport_prepare(transport, rate)
    ob_transport_set_tempo(transport, tempo)
  }

  deinit { ob_transport_destroy(transport) }

  @discardableResult
  func cycle(_ frames: Int = 256) -> ObClock {
    let clock = ob_transport_cycle(transport, sampleTime, UInt32(frames))!.pointee
    sampleTime += Double(frames)
    return clock
  }

  /// Runs whole cycles until the beat reaches `beat` (stops at the cycle that crosses it).
  @discardableResult
  func run(to beat: Double, frames: Int = 256) -> ObClock {
    var clock = cycle(frames)
    while ob_clock_beat_at(&clock, Double(frames)) < beat { clock = cycle(frames) }
    return clock
  }

  var state: ObTransportState {
    var state = ObTransportState()
    ob_transport_state(transport, &state)
    return state
  }

  func chord(_ tones: [UInt8], notes: [UInt8] = [], degree: UInt8 = 1, timing: Int = OB_TIMING_BAR) {
    var chord = ObChord()
    ob_chord_set(&chord, degree, notes, nil, UInt32(notes.count), tones, UInt32(tones.count))
    ob_transport_set_chord(transport, &chord, UInt32(timing))
  }
}

@Suite struct TransportTests {
  @Test func beatFollowsTheFrames() {
    let h = TransportHarness()
    for i in 0..<10 {
      let clock = h.cycle(2400)
      #expect(abs(clock.beat - Double(i) * 0.1) < 1e-9)
      #expect(abs(clock.beats_per_frame - 1.0 / 24000) < 1e-15)
      #expect(clock.frames == 2400)
    }
    #expect(abs(h.state.beat - 1.0) < 1e-9)
    #expect(h.state.cycles == 10)
  }

  @Test func tempoChangesKeepTheBeatContinuous() {
    let h = TransportHarness()
    h.cycle(24000)
    ob_transport_set_tempo(h.transport, 60)
    let clock = h.cycle(24000)
    #expect(abs(clock.beat - 1.0) < 1e-9)
    #expect(clock.tempo == 60)
    #expect(abs(h.cycle(256).beat - 1.5) < 1e-9)
  }

  @Test func sampleTimeBreaksNeverJumpTheBeat() {
    let h = TransportHarness()
    h.cycle(12000)
    h.sampleTime += 1_000_000  // an overload skipped time
    #expect(abs(h.cycle(12000).beat - 0.5) < 1e-9)
    h.sampleTime = 0  // the engine restarted
    #expect(abs(h.cycle(12000).beat - 1.0) < 1e-9)
    ob_transport_prepare(h.transport, 96000)  // a new device rate
    let clock = h.cycle(256)
    #expect(abs(clock.beat - 1.5) < 1e-9)
    #expect(abs(clock.beats_per_frame - 1.0 / 48000) < 1e-15)
  }

  @Test func missingSampleTimesAreCounted() {
    let h = TransportHarness()
    for _ in 0..<4 { _ = ob_transport_cycle(h.transport, -1, 6000) }
    #expect(abs(ob_transport_cycle(h.transport, -1, 6000)!.pointee.beat - 1.0) < 1e-9)
  }

  @Test func playStartsOnTheNextBeat() {
    let h = TransportHarness()
    h.run(to: 0.3)
    ob_transport_play(h.transport, false)
    var clock = h.cycle()
    #expect(clock.play_beat == 1)
    #expect(clock.stop_beat == .infinity)
    #expect(!ob_clock_running_at(&clock, clock.beat))
    #expect(ob_clock_running_at(&clock, 1))
    #expect(h.state.play_beat == 1)
  }

  @Test func playRightAwayMovesTheGridToMeetIt() {
    let h = TransportHarness()
    h.run(to: 0.3)
    ob_transport_play(h.transport, true)
    var clock = h.cycle()
    #expect(clock.beat == 1)
    #expect(clock.play_beat == 1)
    #expect(ob_clock_running_at(&clock, clock.beat))
  }

  @Test func stopLandsOnTheNextBeatAndPlayCancelsIt() {
    let h = TransportHarness()
    ob_transport_play(h.transport, true)
    h.run(to: 5.2)
    ob_transport_stop(h.transport)
    var clock = h.cycle()
    #expect(clock.stop_beat == 6)
    ob_transport_play(h.transport, false)
    clock = h.cycle()
    #expect(clock.stop_beat == .infinity)
    #expect(clock.play_beat == 0)
  }

  @Test func stopBeforeTheStartMeansNoRun() {
    let h = TransportHarness()
    h.run(to: 0.3)
    ob_transport_play(h.transport, false)
    h.cycle()
    ob_transport_stop(h.transport)
    var clock = h.cycle()
    #expect(clock.stop_beat == clock.play_beat)
    #expect(!ob_clock_running_at(&clock, 1))
    ob_transport_play(h.transport, false)
    #expect(h.cycle().stop_beat == .infinity)
  }

  @Test func chordsAreImmediateWhileStopped() {
    let h = TransportHarness()
    h.run(to: 0.7)
    h.chord([0, 4, 7], notes: [48, 55, 64], degree: 1)
    let clock = h.cycle()
    #expect(!clock.has_next)
    #expect(clock.chord.note_count == 3 && clock.chord.root == 0 && clock.chord.fifth == 7)
    #expect(clock.chord.serial != 0)
    #expect(h.state.chord_degree == 1)
  }

  @Test func chordsWaitForTheNextBarWhileRunning() {
    let h = TransportHarness()
    ob_transport_play(h.transport, true)  // play_beat 0
    h.run(to: 5.5, frames: 333)
    h.chord([5, 9, 0], degree: 4)
    var clock = h.cycle(333)
    #expect(clock.has_next)
    #expect(clock.next_beat == 8)
    #expect(h.state.has_next && h.state.next_degree == 4)
    // The cycle that holds beat 8 changes exactly there; the one after has adopted it.
    clock = h.run(to: 8, frames: 333)
    let frame = ob_clock_change_frame(&clock)
    #expect(frame < clock.frames)
    #expect(ob_clock_beat_at(&clock, Double(frame)) >= 8)
    #expect(ob_clock_beat_at(&clock, Double(frame) - 1) < 8)
    #expect(ob_clock_chord_at(&clock, frame)!.pointee.degree == 4)
    clock = h.cycle(333)
    #expect(!clock.has_next && clock.chord.degree == 4)
  }

  @Test func aChordJustAfterTheBarLineStillLandsAtOnce() {
    let h = TransportHarness()
    ob_transport_play(h.transport, true)
    h.run(to: 4.1)
    h.chord([2, 5, 9], degree: 2)
    let clock = h.cycle()
    #expect(!clock.has_next && clock.chord.degree == 2)
  }

  @Test func beatTimingWaitsForTheNextBeat() {
    let h = TransportHarness()
    ob_transport_play(h.transport, true)
    h.run(to: 2.4)
    h.chord([7, 11, 2], degree: 5, timing: OB_TIMING_BEAT)
    let clock = h.cycle()
    #expect(clock.has_next && clock.next_beat == 3)
  }

  @Test func theLatestChordWinsAndGoingBackCancels() {
    let h = TransportHarness()
    h.chord([0, 4, 7], degree: 1, timing: OB_TIMING_FREE)
    h.cycle()
    ob_transport_play(h.transport, true)
    h.run(to: 1.5)
    h.chord([5, 9, 0], degree: 4)
    h.cycle()
    h.chord([7, 11, 2], degree: 5)
    var clock = h.cycle()
    // Play came in after the first cycle, so bar 1 is beat 1 and bar 2 starts at beat 5.
    #expect(clock.play_beat == 1)
    #expect(clock.has_next && clock.next.degree == 5 && clock.next_beat == 5)
    h.chord([0, 4, 7], degree: 1)
    clock = h.cycle()
    #expect(!clock.has_next && clock.chord.degree == 1)
  }

  @Test func playPendingQueuesTheChordForBarOne() {
    let h = TransportHarness()
    h.run(to: 0.3)
    ob_transport_play(h.transport, false)
    h.cycle()
    h.chord([9, 0, 4], degree: 6)
    let clock = h.cycle()
    #expect(clock.has_next && clock.next_beat == 1)
  }
}
