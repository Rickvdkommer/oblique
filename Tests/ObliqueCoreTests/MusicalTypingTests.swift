import ObliqueCore
import Testing

@Suite struct MusicalTypingTests {
  let a: UInt16 = 0
  let d: UInt16 = 2
  let g: UInt16 = 5
  let k: UInt16 = 40
  let apostrophe: UInt16 = 39
  let z: UInt16 = 6
  let x: UInt16 = 7
  let c: UInt16 = 8
  let v: UInt16 = 9

  @Test func homeRowPlaysAChordFromC3() {
    var typing = MusicalTyping()
    #expect(typing.keyDown(a, isRepeat: false) == [.noteOn(note: 48, velocity: 90)])
    #expect(typing.keyDown(d, isRepeat: false) == [.noteOn(note: 52, velocity: 90)])
    #expect(typing.keyDown(g, isRepeat: false) == [.noteOn(note: 55, velocity: 90)])
    #expect(typing.keyUp(d) == [.noteOff(note: 52)])
    #expect(typing.keyDown(apostrophe, isRepeat: false) == [.noteOn(note: 65, velocity: 90)])
  }

  @Test func keyRepeatIsIgnored() {
    var typing = MusicalTyping()
    _ = typing.keyDown(a, isRepeat: false)
    #expect(typing.keyDown(a, isRepeat: true) == [])
    #expect(typing.keyDown(a, isRepeat: false) == [])
  }

  @Test func octaveShiftKeepsHeldNotesReleasable() {
    var typing = MusicalTyping()
    _ = typing.keyDown(a, isRepeat: false)
    _ = typing.keyDown(x, isRepeat: false)
    #expect(typing.octave == 4)
    #expect(typing.keyUp(a) == [.noteOff(note: 48)])
    #expect(typing.keyDown(a, isRepeat: false) == [.noteOn(note: 60, velocity: 90)])
    for _ in 0..<10 { _ = typing.keyDown(x, isRepeat: false) }
    #expect(typing.octave == 7)
    for _ in 0..<10 { _ = typing.keyDown(z, isRepeat: false) }
    #expect(typing.octave == 1)
  }

  @Test func velocityStepsWithCAndV() {
    var typing = MusicalTyping()
    _ = typing.keyDown(v, isRepeat: false)
    #expect(typing.velocity == 110)
    for _ in 0..<5 { _ = typing.keyDown(v, isRepeat: false) }
    #expect(typing.velocity == 127)
    for _ in 0..<10 { _ = typing.keyDown(c, isRepeat: false) }
    #expect(typing.velocity == 30)
    #expect(typing.keyDown(a, isRepeat: false) == [.noteOn(note: 48, velocity: 30)])
  }

  @Test func tabTapsHoldAndEscapePanics() {
    var typing = MusicalTyping()
    #expect(typing.keyDown(48, isRepeat: false) == [.holdTap])
    #expect(typing.keyDown(48, isRepeat: true) == [])
    #expect(typing.keyUp(48) == [])
    _ = typing.keyDown(a, isRepeat: false)
    #expect(typing.keyDown(53, isRepeat: false) == [.panic])
    #expect(typing.keyUp(a) == [])
  }

  @Test func spaceStartsAndStopsTheGroove() {
    var typing = MusicalTyping()
    #expect(typing.keyDown(49, isRepeat: false) == [.transportToggle])
    #expect(typing.keyDown(49, isRepeat: true) == [])
    #expect(typing.keyUp(49) == [])
  }

  @Test func numberKeysToggleGrooveLayers() {
    var typing = MusicalTyping()
    let keys: [UInt16] = [18, 19, 20, 21, 23, 22]
    for (key, layer) in zip(keys, GrooveLayer.allCases) {
      #expect(typing.keyDown(key, isRepeat: false) == [.layerToggle(layer)])
      #expect(typing.keyDown(key, isRepeat: true) == [])
      #expect(typing.keyUp(key) == [])
    }
  }

  @Test func returnTogglesFreeze() {
    var typing = MusicalTyping()
    #expect(typing.keyDown(36, isRepeat: false) == [.freezeToggle])
    #expect(typing.keyDown(36, isRepeat: true) == [])
    #expect(typing.keyUp(36) == [])
  }

  @Test func sameNoteFromTwoKeysSoundsOnceAndStopsWithTheLastKey() {
    var typing = MusicalTyping()
    #expect(typing.keyDown(k, isRepeat: false) == [.noteOn(note: 60, velocity: 90)])
    _ = typing.keyDown(x, isRepeat: false)
    #expect(typing.keyDown(a, isRepeat: false) == [])
    #expect(typing.keyUp(k) == [])
    #expect(typing.keyUp(a) == [.noteOff(note: 60)])
  }

  @Test func releaseAllStopsEverythingHeld() {
    var typing = MusicalTyping()
    _ = typing.keyDown(a, isRepeat: false)
    _ = typing.keyDown(g, isRepeat: false)
    #expect(typing.releaseAll() == [.noteOff(note: 48), .noteOff(note: 55)])
    #expect(typing.keyUp(a) == [])
    #expect(typing.releaseAll() == [])
  }

  @Test func otherKeysPassThrough() {
    var typing = MusicalTyping()
    #expect(typing.keyDown(12, isRepeat: false) == nil)
    #expect(typing.keyUp(12) == nil)
  }

  @Test func labelsFollowTheOctave() {
    var typing = MusicalTyping()
    #expect(typing.label(for: 48) == "A")
    #expect(typing.label(for: 61) == "O")
    #expect(typing.label(for: 65) == "'")
    #expect(typing.label(for: 66) == nil)
    _ = typing.keyDown(z, isRepeat: false)
    #expect(typing.label(for: 36) == "A")
  }
}
