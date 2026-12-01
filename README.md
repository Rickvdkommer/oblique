# Oblique

A hands-only music machine for the Mac, tuned for melodic house (Ben Böhmer / Anjunadeep): your left hand plays chords by counting fingers, your right hand shapes the sound, the groove (drums + a bass that follows your chords) keeps time, and you run it with the mouse. Sparkle plays melody from whatever chord you hold. Keys (Nektar SE25 or the laptop keyboard) still play on top.

## Run it

```bash
scripts/build-app.sh --open
```

Builds `build/Oblique.app`, signs it with your Apple Development identity (so the camera permission sticks between rebuilds) and opens it. The first launch asks for camera access.

Requires macOS 26 and Xcode 26 (Swift 6.2), and an Apple Development signing certificate in your keychain (a free Apple ID in Xcode is enough).

Hear it without the camera or keyboard (pads, the groove coming in on bar 3, chords on the bar lines, a filter sweep):

```bash
swift run -c release oblique-render house.wav
```

Tests:

```bash
swift test
```

## The groove

**Space** (or the big ▶ in the groove strip) starts the groove on the next beat — that beat is bar 1. Space again stops it on the next beat. Pads and Sparkle keep going either way.

The groove strip has a row per layer: **Kick, Clap, Hats, Shaker, Perc, Bass**. Click a name (or press **1–6**) to switch it on or off, pick a pattern from its menu; the 16 lights show the pattern and where the beat is. Changes wait for the next bar line (the name is dashed while it waits), so everything lands in time.

- **Bass** plays the root of your left-hand chord (and its fifth/octave, per pattern). While it plays, the pad leaves its own low root to it.
- **Swing** pushes the off-beat 16ths of hats, shaker and perc (the bass half as much).
- **Pump** ducks pads, Sparkle and their tails under every kick.
- **Chords: Bar / Beat / Free** — while the groove runs, a new chord waits for the next bar (or beat). The chord card shows "next: … in 3 beats". A chord shown just after a bar line still lands at once. When the groove is stopped, chords change straight away.

Tempo is in the top bar (default 122 BPM).

## Playing with hands

Only hands above the dashed line in the camera view count. Pick the **key** in the top bar (default C major).

**Left hand — chords.** Hold up 1–5 fingers (thumb-first or index-first, both work) until the ring fills. The fingers play the five chords the key leans on most:

| Fingers | Major (C) | Minor (A) |
|---|---|---|
| 1 | I · C | i · Am |
| 2 | ii · Dm | VI · F |
| 3 | vi · Am | III · C |
| 4 | IV · F | iv · Dm |
| 5 | V · G7 | VII · G7 |

Dorian, Lydian and Mixolydian have their own five (shown in the side panel). **Clear** voicings (default) are triads whose top note moves with every change, so chords are easy to tell apart; **Lush** gives the soft ninth chords.

**Suggestions:** under the chord, "TRY" shows up to three finger counts with the chord they play — the first finishes the well-known loop you're following (e.g. after I–V–vi it offers 4 · F, "completes I–V–vi–IV"), the others fit by harmony. The side panel marks them too.

Chords are voice-led, so changes glide. **Fist** (held a moment) stops the chord. **Drop your hand** and it keeps ringing — rest your arm.

**Right hand — effects.**
- **Palm to the camera:** open ↔ fist sets the current effect (starts on Filter).
- **Turn your hand over** (back of the hand to the camera): the menu opens. Show 1–5 fingers until the ring fills:

| Fingers | Effect | What your open hand does |
|---|---|---|
| 1 | Filter | dark ↔ bright — the whole mix, drums included (or pads only, set in the side panel) |
| 2 | Space | more reverb and shimmer |
| 3 | Unison | a wider, fuller stack of detuned copies (fist = one clean voice) |
| 4 | Sparkle | busier arpeggio from your chord |
| 5 | Grains | more granular smear |

- **Turn your palm back:** you're setting the effect you picked. It only starts moving once your hand passes its current value ("open/close to grab"), so nothing jumps. Turning back without picking changes nothing.

**Sparkle** plays the chord as a figure: Up-down at 1/16 by default; Up, Down, Leap, or **Hop** (random notes leaping between low and high octaves) in the side panel, at 1/8, 1/16 or 1/8 triplets.

**Calibrate** (top bar) once: open, relaxed and fist for each hand, then a short 1–5 counting practice with the left hand. It also fixes left/right if they're swapped.

Tips: a lamp in front of you, no window behind you. Turn off Portrait/Studio Light camera effects.

## Sounds

Presets come in two groups: **House** (House Chords, Pluck, Stab, Keys — fast attacks, short tails, dotted-1/8 echo) and **Ambient** (Airports, Glass, Tines, Deep, Choir — the original slow sounds).

## Keys

Plug in the SE25 (any MIDI keyboard works; all channels), or play the Mac keyboard. With no MIDI device connected, the key strip shows which letter plays which note:

| Keys | Does |
|---|---|
| A S D F G H J K L ; ' | white keys, C up to the F above the next C |
| W E T Y U O P | black keys |
| Z / X | octave down / up (starts at C3) |
| C / V | velocity down / up (30 · 50 · 70 · 90 · 110 · 127) |
| Space | groove play / stop |
| 1–6 | groove layers on/off (kick, clap, hats, shaker, perc, bass) |
| Tab | Hold (same as S on the SE25) |
| Return | Freeze on/off |
| Esc | panic |

**Hold** — hold a chord and tap **S** (or Tab): those notes keep ringing while you play on top. Hold a new chord + tap S to swap; tap S with no keys down to let go. The left hand's chords are never latched by Hold.

**Freeze and Stutter** are buttons in the side panel (Return toggles Freeze); the tape **Echo** is a slider there too (off by default). **Record** writes a 24-bit WAV to `~/Music/Oblique`.

## Layout

```
Sources/ObliqueDSP       C: transport, synth + Sparkle, groove (drums + bass), effects, master
                         (real-time safe, -Werror=function-effects)
Sources/ObliqueAUBridge  Obj-C: Audio Unit render blocks + CoreMIDI receive block
Sources/ObliqueAudio     Swift: Audio Units, engine graph, chord player, MIDI input, recorder
Sources/ObliqueCore      Swift: hand measurement, finger counting, harmony, play controller, settings
Sources/ObliqueHands     Swift: camera + Vision + hand session
Sources/Oblique          SwiftUI app
Sources/oblique-render   CLI demo renderer
```

Audio graph: synth → FX → master → output. The master runs the one musical clock (the transport), renders the groove, ducks and high-passes the pads while the groove plays, and holds the whole-mix filter and the final limiter. Every part reads the same clock, so chords, drums, bass and Sparkle line up to the sample.

Settings live in `~/Library/Application Support/Oblique/settings.json`.

## License

MIT — see [LICENSE](LICENSE).
