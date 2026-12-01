import ObliqueDSP
import Testing

private final class Collector {
  var messages: [UInt32] = []

  var noteOffs: [UInt32] { messages.filter { ob_msg_status($0) & 0xF0 == 0x80 }.map(ob_msg_data1) }
  var noteOns: [UInt32] { messages.filter { ob_msg_status($0) & 0xF0 == 0x90 }.map(ob_msg_data1) }
}

private final class RouterHarness {
  let router = ob_router_create()!
  let out = Collector()

  deinit { ob_router_destroy(router) }

  func send(_ source: UInt32 = 0, _ status: UInt32, _ d1: UInt32, _ d2: UInt32) {
    ob_router_handle(router, ob_pack(source, status, d1, d2), { context, message in
      Unmanaged<Collector>.fromOpaque(context!).takeUnretainedValue().messages.append(message)
    }, Unmanaged.passUnretained(out).toOpaque())
  }

  func down(_ note: UInt32, source: UInt32 = 0) { send(source, 0x90, note, 100) }
  func up(_ note: UInt32, source: UInt32 = 0) { send(source, 0x80, note, 0) }
  func tapS(source: UInt32 = 0) {
    send(source, 0xB0, 64, 127)
    send(source, 0xB0, 64, 0)
  }
  func command(_ command: Int, _ argument: UInt32 = 0) { send(OB_SOURCE_APP, OB_MSG_COMMAND, UInt32(command), argument) }

  var latched: Set<UInt32> {
    var held: (UInt64, UInt64) = (0, 0)
    var latched: (UInt64, UInt64) = (0, 0)
    withUnsafeMutableBytes(of: &held) { h in
      withUnsafeMutableBytes(of: &latched) { l in
        ob_router_state(router, h.baseAddress!.assumingMemoryBound(to: UInt64.self), l.baseAddress!.assumingMemoryBound(to: UInt64.self))
      }
    }
    return Set((0..<128).filter { note in
      let word = note < 64 ? latched.0 : latched.1
      return word & (1 << UInt64(note & 63)) != 0
    }.map(UInt32.init))
  }

  func clear() { out.messages.removeAll() }
}

@Suite struct RouterTests {
  @Test func captureLatchKeepsChordAfterRelease() {
    let r = RouterHarness()
    [60, 64, 67].forEach { r.down($0) }
    r.tapS()
    r.clear()
    [60, 64, 67].forEach { r.up($0) }
    #expect(r.out.noteOffs.isEmpty)
    #expect(r.latched == [60, 64, 67])
  }

  @Test func holdCCIsConsumed() {
    let r = RouterHarness()
    r.tapS()
    #expect(r.out.messages.isEmpty)
  }

  @Test func tapWithNewChordSwapsLatch() {
    let r = RouterHarness()
    [60, 64, 67].forEach { r.down($0) }
    r.tapS()
    [60, 64, 67].forEach { r.up($0) }
    r.clear()
    [62, 65, 69].forEach { r.down($0) }
    r.tapS()
    #expect(Set(r.out.noteOffs) == [60, 64, 67])
    [62, 65, 69].forEach { r.up($0) }
    #expect(r.latched == [62, 65, 69])
  }

  @Test func tapWithNoKeysReleasesLatch() {
    let r = RouterHarness()
    [60, 64].forEach { r.down($0) }
    r.tapS()
    [60, 64].forEach { r.up($0) }
    r.clear()
    r.tapS()
    #expect(Set(r.out.noteOffs) == [60, 64])
    #expect(r.latched.isEmpty)
  }

  @Test func melodyPlaysOverLatchedChord() {
    let r = RouterHarness()
    [48, 55].forEach { r.down($0) }
    r.tapS()
    [48, 55].forEach { r.up($0) }
    r.clear()
    r.down(72)
    r.up(72)
    #expect(r.out.noteOns == [72])
    #expect(r.out.noteOffs == [72])
    #expect(r.latched == [48, 55])
  }

  @Test func replayingLatchedNoteRetriggersAndStaysLatched() {
    let r = RouterHarness()
    r.down(60)
    r.tapS()
    r.up(60)
    r.clear()
    r.down(60)
    r.up(60)
    #expect(r.out.noteOffs == [60])
    #expect(r.out.noteOns == [60])
    #expect(r.latched == [60])
  }

  @Test func allNotesOffAndPanicClearEverything() {
    let r = RouterHarness()
    [60, 64].forEach { r.down($0) }
    r.tapS()
    r.down(72)
    r.clear()
    r.send(0, 0xB0, 123, 0)
    #expect(Set(r.out.noteOffs) == [60, 64, 72])
    #expect(r.latched.isEmpty)

    r.down(50)
    r.clear()
    r.command(OB_CMD_PANIC)
    #expect(r.out.noteOffs == [50])
    #expect(r.out.messages.contains { ob_msg_status($0) == 0xB0 && ob_msg_data1($0) == 120 })
  }

  @Test func unpluggedSourceReleasesItsKeys() {
    let r = RouterHarness()
    r.down(50, source: 3)
    r.down(52, source: 4)
    r.clear()
    r.command(OB_CMD_RELEASE_SOURCE, 3)
    #expect(r.out.noteOffs == [50])
  }

  @Test func sameKeyFromTwoSourcesNeedsBothReleases() {
    let r = RouterHarness()
    r.down(60, source: 1)
    r.down(60, source: 2)
    r.clear()
    r.up(60, source: 1)
    #expect(r.out.noteOffs.isEmpty)
    r.up(60, source: 2)
    #expect(r.out.noteOffs == [60])
  }

  @Test func replaceModeLatchesUntilNextChord() {
    let r = RouterHarness()
    ob_router_configure(r.router, UInt32(OB_HOLD_REPLACE), 64)
    r.tapS()
    [60, 64].forEach { r.down($0) }
    [60, 64].forEach { r.up($0) }
    #expect(r.out.noteOffs.isEmpty)
    r.clear()
    r.down(62)
    #expect(Set(r.out.noteOffs) == [60, 64])
    r.up(62)
    #expect(r.latched == [62])
    r.clear()
    r.tapS()
    #expect(r.out.noteOffs == [62])
  }

  @Test func handsChordIsNeverLatched() {
    let r = RouterHarness()
    r.down(60, source: OB_SOURCE_HANDS)
    r.down(64, source: OB_SOURCE_HANDS)
    r.tapS()
    #expect(r.latched.isEmpty)
    r.clear()
    r.up(60, source: OB_SOURCE_HANDS)
    #expect(r.out.noteOffs == [60])
  }

  @Test func holdTapLatchesPlayedKeysButNotTheHandsChord() {
    let r = RouterHarness()
    r.down(48, source: OB_SOURCE_HANDS)
    r.down(72)
    r.tapS()
    #expect(r.latched == [72])
    r.clear()
    r.up(48, source: OB_SOURCE_HANDS)
    r.up(72)
    #expect(r.out.noteOffs == [48])
  }

  @Test func replaceModeIgnoresTheHandsChord() {
    let r = RouterHarness()
    ob_router_configure(r.router, UInt32(OB_HOLD_REPLACE), 64)
    r.tapS()
    r.down(60)
    r.up(60)
    r.clear()
    r.down(50, source: OB_SOURCE_HANDS)
    #expect(r.out.noteOffs.isEmpty)
    #expect(r.latched == [60])
  }

  @Test func otherMessagesPassThrough() {
    let r = RouterHarness()
    r.send(0, 0xE0, 0, 100)
    r.send(0, 0xB0, 1, 64)
    #expect(r.out.messages.count == 2)
  }

  @Test func learnedHoldCCLetsSustainPassThrough() {
    let r = RouterHarness()
    ob_router_configure(r.router, UInt32(OB_HOLD_CAPTURE), 20)
    r.send(0, 0xB0, 64, 127)
    #expect(r.out.messages.count == 1)
    r.down(60)
    r.send(0, 0xB0, 20, 127)
    r.up(60)
    #expect(r.latched == [60])
  }
}
