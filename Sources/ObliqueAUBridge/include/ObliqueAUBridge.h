#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioToolbox/AUAudioUnitImplementation.h>
#import <CoreMIDI/CoreMIDI.h>
#include "ObliqueDSP.h"

NS_ASSUME_NONNULL_BEGIN

/// Source tag for MIDI that arrives through the Audio Unit's own event list.
#define OBLIQUE_HOST_SOURCE 30u

/// Preallocated scratch buffers owned by one Audio Unit, plus the engine-wide kernels its
/// render block uses (the transport, and for the master the groove).
typedef struct ObliqueBuffers ObliqueBuffers;

ObliqueBuffers *ObliqueBuffersCreate(uint32_t maxFrames);
void ObliqueBuffersDestroy(ObliqueBuffers *buffers);
/// Control thread, before rendering starts.
void ObliqueBuffersAttach(ObliqueBuffers *buffers, ObTransport *_Nullable transport, ObGroove *_Nullable groove);

/// Render blocks that never touch Swift or Objective-C objects on the audio thread.
/// The master runs the transport once per cycle (before pulling its input) and renders the
/// groove; the synth and FX, rendered inside that pull, read the cycle's clock.
AUInternalRenderBlock ObliqueMakeSynthRenderBlock(ObSynth *synth, ObliqueBuffers *buffers);
AUInternalRenderBlock ObliqueMakeFXRenderBlock(ObFX *fx, ObliqueBuffers *buffers);
AUInternalRenderBlock ObliqueMakeMasterRenderBlock(ObMaster *master, ObliqueBuffers *buffers);

/// Creates a MIDI 1.0 input port whose real-time receive block packs channel-voice
/// messages (source = the refCon passed to MIDIPortConnectSource, 0...30) into the rings.
OSStatus ObliqueCreateMIDIInputPort(MIDIClientRef client, CFStringRef name, ObRing *synthRing,
                                    ObRing *_Nullable monitorRing, MIDIPortRef *outPort);

NS_ASSUME_NONNULL_END
