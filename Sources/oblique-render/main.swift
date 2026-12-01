import AVFoundation
import Foundation
import ObliqueDSP

// Renders a scripted house performance straight from the C kernels, in the engine's render
// order (transport cycle → synth → FX → groove → master): pads alone, the groove coming in on
// bar 3, left-hand chords landing on bar lines, Sparkle as a 1/16 arp, a filter sweep down and
// back up into the last section. Usage: oblique-render [out.wav] [--pads-only | --groove-only]

let sampleRate = 48000.0
let block = 256
let tempo: Float = 122
let beatSeconds = 60.0 / Double(tempo)
let bars = 18
let seconds = Double(bars * 4) * beatSeconds + 2
let controlRate = 30.0
let arguments = CommandLine.arguments.dropFirst()
let output = URL(fileURLWithPath: arguments.first { !$0.hasPrefix("--") } ?? "house.wav")
let padsOnly = arguments.contains("--pads-only")
let grooveOnly = arguments.contains("--groove-only")

let transport = ob_transport_create()!
let synth = ob_synth_create()!
let fx = ob_fx_create()!
let groove = ob_groove_create()!
let master = ob_master_create()!
ob_transport_prepare(transport, sampleRate)
ob_transport_set_tempo(transport, tempo)
ob_synth_prepare(synth, sampleRate, UInt32(block))
ob_fx_prepare(fx, sampleRate, UInt32(block))
ob_groove_prepare(groove, sampleRate, UInt32(block))
ob_master_prepare(master, sampleRate, UInt32(block))
ob_master_set_input_latency(master, ob_fx_latency_frames(fx))

// House Chords, roughly as the preset sets it.
let pad: [(Int, Float)] = [
  (OB_SYNTH_OSC1_WAVE, 2), (OB_SYNTH_OSC2_WAVE, 3), (OB_SYNTH_OSC2_LEVEL, 0.5), (OB_SYNTH_OSC2_DETUNE, 9),
  (OB_SYNTH_PULSE_WIDTH, 0.4), (OB_SYNTH_SUB_LEVEL, 0), (OB_SYNTH_NOISE_LEVEL, 0.01), (OB_SYNTH_DRIFT, 0.2),
  (OB_SYNTH_FILTER_CUTOFF, 1500), (OB_SYNTH_FILTER_RESONANCE, 0.2), (OB_SYNTH_FILTER_ENV, 1.6),
  (OB_SYNTH_AMP_ATTACK, 0.012), (OB_SYNTH_AMP_DECAY, 0.9), (OB_SYNTH_AMP_SUSTAIN, 0.55), (OB_SYNTH_AMP_RELEASE, 0.45),
  (OB_SYNTH_FILT_ATTACK, 0.005), (OB_SYNTH_FILT_DECAY, 0.6), (OB_SYNTH_FILT_SUSTAIN, 0.35), (OB_SYNTH_FILT_RELEASE, 0.4),
  (OB_SYNTH_LFO_FILTER, 0.15), (OB_SYNTH_VELOCITY, 0.6), (OB_SYNTH_LEVEL, 0),
  (OB_SYNTH_ARP_MODE, Float(OB_ARP_UP_DOWN)), (OB_SYNTH_ARP_RATE, 1), (OB_SYNTH_ARP_RANGE, 2),
  (OB_SYNTH_ARP_GATE, 0.25), (OB_SYNTH_ARP_DECAY, 0.3),
]
for (id, value) in pad { ob_synth_set_param(synth, UInt32(id), value) }
for (id, value) in [(OB_FX_REVERB_SIZE, Float(0.55)), (OB_FX_REVERB_DECAY, 3), (OB_FX_REVERB_DAMPING, 0.5),
                    (OB_FX_ECHO_DIVISION, 3), (OB_FX_ECHO_TONE, 3200), (OB_FX_ECHO_WOW, 0.15),
                    (OB_FX_REVERB_MIX, 0.3), (OB_FX_ECHO_MIX, 0.18), (OB_FX_ECHO_FEEDBACK, 0.35)] {
  ob_fx_set_param(fx, UInt32(id), value)
}
ob_groove_set_param(groove, UInt32(OB_GROOVE_SHAKER_ON), 0)
ob_groove_set_param(groove, UInt32(OB_GROOVE_PERC_ON), 0)
if padsOnly {
  for layer in 0..<OB_GROOVE_LAYER_COUNT { ob_groove_set_param(groove, UInt32(OB_GROOVE_KICK_ON + layer), 0) }
}
if grooveOnly { ob_synth_set_param(synth, UInt32(OB_SYNTH_LEVEL), -24) }

struct DemoChord {
  let degree: UInt8
  let notes: [UInt8]   // bass first
  let tones: [UInt8]   // root first
}

// i – VI – III – VII in A minor, voice-led ninth chords.
let chords = [
  DemoChord(degree: 1, notes: [45, 55, 60, 64, 71], tones: [9, 0, 4, 7, 11]),
  DemoChord(degree: 6, notes: [41, 57, 60, 64, 67], tones: [5, 9, 0, 4, 7]),
  DemoChord(degree: 3, notes: [36, 55, 59, 62, 64], tones: [0, 4, 7, 11, 2]),
  DemoChord(degree: 7, notes: [43, 57, 59, 62, 65], tones: [7, 11, 2, 5, 9]),
]

nonisolated(unsafe) var groovePlaying = false

/// What the app's ChordPlayer does: the whole chord to the transport; the pad leaves its low
/// root to the bass while the groove plays.
@MainActor func play(_ chord: DemoChord, timing: Int) {
  var notes = chord.notes
  if groovePlaying { notes.removeFirst() }
  let velocities = [UInt8](repeating: 84, count: notes.count)
  var c = ObChord()
  ob_chord_set(&c, chord.degree, notes, velocities, UInt32(notes.count), chord.tones, UInt32(chord.tones.count))
  ob_transport_set_chord(transport, &c, UInt32(timing))
}

func ramp(_ t: Double, _ from: Double, _ to: Double, _ a: Float, _ b: Float) -> Float {
  let x = min(max((t - from) / (to - from), 0), 1)
  return a + (b - a) * Float(x * x * (3 - 2 * x))
}

func logRamp(_ t: Double, _ from: Double, _ to: Double, _ a: Float, _ b: Float) -> Float {
  exp(ramp(t, from, to, log(a), log(b)))
}

/// Seconds at `bar` (1-based) of the song, with the groove starting on bar 3.
func at(bar: Double) -> Double { (bar - 1) * 4 * beatSeconds }

struct Event {
  let time: Double
  let action: @MainActor () -> Void
}

var events: [Event] = [
  Event(time: 0) { play(chords[0], timing: OB_TIMING_FREE) },
  // Start a beat early: the groove comes in on the next beat, which is bar 3's downbeat.
  Event(time: at(bar: 3) - 0.6 * beatSeconds) {
    ob_transport_play(transport, false)
    groovePlaying = true
    play(chords[0], timing: OB_TIMING_FREE)
  },
]
// A chord every two bars from bar 5, gestured ~0.6 beat before the bar line.
for (index, bar) in stride(from: 5, through: bars, by: 2).enumerated() {
  let chord = chords[(index + 1) % chords.count]
  events.append(Event(time: at(bar: Double(bar)) - 0.6 * beatSeconds) { play(chord, timing: OB_TIMING_BAR) })
}
events.sort { $0.time < $1.time }

let total = Int(seconds * sampleRate)
let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total))!
buffer.frameLength = AVAudioFrameCount(total)
let left = buffer.floatChannelData![0]
let right = buffer.floatChannelData![1]
let grooveLeft = UnsafeMutablePointer<Float>.allocate(capacity: block)
let grooveRight = UnsafeMutablePointer<Float>.allocate(capacity: block)
let duck = UnsafeMutablePointer<Float>.allocate(capacity: block)

var nextEvent = 0
var nextControl = 0.0
var frame = 0
var worstReduction: Float = 0
while frame < total {
  let t = Double(frame) / sampleRate
  while nextEvent < events.count, events[nextEvent].time <= t {
    events[nextEvent].action()
    nextEvent += 1
  }
  if t >= nextControl {
    nextControl += 1 / controlRate
    // Sparkle comes in from bar 5; the whole mix filters down over bars 13-14 and opens on 15.
    ob_synth_set_param(synth, UInt32(OB_SYNTH_ARP_DENSITY), ramp(t, at(bar: 5), at(bar: 7), 0, 0.85))
    let cutoff = t < at(bar: 15) ? logRamp(t, at(bar: 13), at(bar: 15) - 0.2, 20000, 400) : logRamp(t, at(bar: 15), at(bar: 15) + 0.3, 400, 20000)
    ob_master_set_param(master, UInt32(OB_MASTER_FILTER_CUTOFF), cutoff)
  }
  let n = min(block, total - frame)
  let clock = ob_transport_cycle(transport, Double(frame), UInt32(n))
  ob_synth_render(synth, left + frame, right + frame, UInt32(n), clock, 0)
  ob_fx_process(fx, left + frame, right + frame, UInt32(n), clock)
  ob_groove_render(groove, grooveLeft, grooveRight, duck, UInt32(n), clock)
  ob_master_process(master, left + frame, right + frame, grooveLeft, grooveRight, duck, UInt32(n), clock)
  worstReduction = max(worstReduction, ob_master_meter(master, UInt32(OB_MASTER_METER_LIMITER_GR)))
  frame += n
}

var peak: Float = 0
var finite = true
var sum = 0.0
for i in 0..<total {
  peak = max(peak, abs(left[i]), abs(right[i]))
  sum += Double(left[i] * left[i])
  if !left[i].isFinite || !right[i].isFinite { finite = false }
}

let settings: [String: Any] = [
  AVFormatIDKey: kAudioFormatLinearPCM,
  AVSampleRateKey: sampleRate,
  AVNumberOfChannelsKey: 2,
  AVLinearPCMBitDepthKey: 24,
  AVLinearPCMIsFloatKey: false,
]
let file = try AVAudioFile(forWriting: output, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
try file.write(from: buffer)
file.close()
var state = ObTransportState()
ob_transport_state(transport, &state)
print(String(
  format: "Wrote %@ — %.1f s at %.0f BPM, peak %.1f dBFS, RMS %.1f dBFS, limiter up to %.1f dB, finite: %@, sparkle notes: %u, bars played: %.1f, safety trips: %.0f/%.0f",
  output.path, seconds, Double(tempo), 20 * log10(max(peak, 1e-9)), 10 * log10(max(sum / Double(total), 1e-18)),
  worstReduction, finite ? "yes" : "no", ob_synth_sparkle_fired(synth), (state.beat - state.play_beat) / 4,
  ob_fx_meter(fx, UInt32(OB_FX_METER_SAFETY_TRIPS)), ob_master_meter(master, UInt32(OB_MASTER_METER_SAFETY_TRIPS))
))
ob_master_destroy(master)
ob_groove_destroy(groove)
ob_fx_destroy(fx)
ob_synth_destroy(synth)
ob_transport_destroy(transport)
