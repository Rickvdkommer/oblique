#import "ObliqueAUBridge.h"
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

struct ObliqueBuffers {
  uint32_t maxFrames;
  float *left;
  float *right;
  AudioBufferList *list;
  ObTransport *transport;
  ObGroove *groove;
  float *grooveLeft;
  float *grooveRight;
  float *duck;
};

ObliqueBuffers *ObliqueBuffersCreate(uint32_t maxFrames) {
  ObliqueBuffers *buffers = calloc(1, sizeof(ObliqueBuffers));
  buffers->maxFrames = maxFrames;
  buffers->left = calloc(maxFrames, sizeof(float));
  buffers->right = calloc(maxFrames, sizeof(float));
  buffers->list = calloc(1, offsetof(AudioBufferList, mBuffers) + 2 * sizeof(AudioBuffer));
  return buffers;
}

void ObliqueBuffersDestroy(ObliqueBuffers *buffers) {
  free(buffers->left);
  free(buffers->right);
  free(buffers->list);
  free(buffers->grooveLeft);
  free(buffers->grooveRight);
  free(buffers->duck);
  free(buffers);
}

void ObliqueBuffersAttach(ObliqueBuffers *buffers, ObTransport *transport, ObGroove *groove) {
  buffers->transport = transport;
  if (groove && !buffers->grooveLeft) {
    buffers->grooveLeft = calloc(buffers->maxFrames, sizeof(float));
    buffers->grooveRight = calloc(buffers->maxFrames, sizeof(float));
    buffers->duck = calloc(buffers->maxFrames, sizeof(float));
  }
  buffers->groove = groove;
}

static const uint8_t kUMPWordCount[16] = {1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4};

static void handleSynthEvent(ObSynth *synth, const AURenderEvent *event) OB_REALTIME {
  switch (event->head.eventType) {
    case AURenderEventParameter:
    case AURenderEventParameterRamp:
      ob_synth_set_param(synth, (uint32_t)event->parameter.parameterAddress, event->parameter.value);
      break;
    case AURenderEventMIDI: {
      uint16_t length = event->MIDI.length;
      if (length == 0) break;
      uint32_t d1 = length > 1 ? event->MIDI.data[1] : 0;
      uint32_t d2 = length > 2 ? event->MIDI.data[2] : 0;
      ob_synth_handle(synth, ob_pack(OBLIQUE_HOST_SOURCE, event->MIDI.data[0], d1, d2));
      break;
    }
    case AURenderEventMIDIEventList: {
      const MIDIEventList *list = &event->MIDIEventsList.eventList;
      const MIDIEventPacket *packet = &list->packet[0];
      for (UInt32 p = 0; p < list->numPackets; p++) {
        UInt32 w = 0;
        while (w < packet->wordCount) {
          uint32_t word = packet->words[w];
          uint32_t type = word >> 28;
          if (type == 0x2) {
            ob_synth_handle(synth, ob_pack(OBLIQUE_HOST_SOURCE, (word >> 16) & 0xFF, (word >> 8) & 0x7F, word & 0x7F));
          }
          w += kUMPWordCount[type];
        }
        packet = MIDIEventPacketNext(packet);
      }
      break;
    }
    default:
      break;
  }
}

static void bindOutput(AudioBufferList *output, ObliqueBuffers *buffers, AUAudioFrameCount frameCount) OB_REALTIME {
  for (UInt32 i = 0; i < output->mNumberBuffers; i++) {
    if (output->mBuffers[i].mData == NULL) output->mBuffers[i].mData = i == 0 ? buffers->left : buffers->right;
    output->mBuffers[i].mDataByteSize = frameCount * (UInt32)sizeof(float);
  }
}

AUInternalRenderBlock ObliqueMakeSynthRenderBlock(ObSynth *synth, ObliqueBuffers *buffers) {
  return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *actionFlags, const AudioTimeStamp *timestamp,
                            AUAudioFrameCount frameCount, NSInteger outputBusNumber, AudioBufferList *outputData,
                            const AURenderEvent *realtimeEventListHead,
                            AURenderPullInputBlock __unsafe_unretained pullInputBlock) OB_REALTIME {
    (void)actionFlags;
    (void)outputBusNumber;
    (void)pullInputBlock;
    if (frameCount > buffers->maxFrames) return kAudioUnitErr_TooManyFramesToProcess;
    bindOutput(outputData, buffers, frameCount);
    float *left = outputData->mBuffers[0].mData;
    float *right = outputData->mNumberBuffers > 1 ? outputData->mBuffers[1].mData : buffers->right;

    const ObClock *clock = buffers->transport ? ob_transport_clock(buffers->transport) : NULL;
    AUEventSampleTime start = (AUEventSampleTime)timestamp->mSampleTime;
    const AURenderEvent *event = realtimeEventListHead;
    AUAudioFrameCount done = 0;
    while (done < frameCount) {
      while (event && event->head.eventSampleTime <= start + (AUEventSampleTime)done) {
        handleSynthEvent(synth, event);
        event = event->head.next;
      }
      AUAudioFrameCount segment = frameCount - done;
      if (event) {
        AUEventSampleTime until = event->head.eventSampleTime - start;
        if (until > (AUEventSampleTime)done && until < (AUEventSampleTime)frameCount) {
          segment = (AUAudioFrameCount)(until - (AUEventSampleTime)done);
        }
      }
      ob_synth_render(synth, left + done, right + done, segment, clock, done);
      done += segment;
    }
    for (; event; event = event->head.next) handleSynthEvent(synth, event);
    return noErr;
  };
}

AUInternalRenderBlock ObliqueMakeFXRenderBlock(ObFX *fx, ObliqueBuffers *buffers) {
  return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *actionFlags, const AudioTimeStamp *timestamp,
                            AUAudioFrameCount frameCount, NSInteger outputBusNumber, AudioBufferList *outputData,
                            const AURenderEvent *realtimeEventListHead,
                            AURenderPullInputBlock __unsafe_unretained pullInputBlock) OB_REALTIME {
    (void)outputBusNumber;
    if (frameCount > buffers->maxFrames) return kAudioUnitErr_TooManyFramesToProcess;
    if (!pullInputBlock) return kAudioUnitErr_NoConnection;

    AudioBufferList *input = buffers->list;
    input->mNumberBuffers = 2;
    input->mBuffers[0] = (AudioBuffer){1, frameCount * (UInt32)sizeof(float), buffers->left};
    input->mBuffers[1] = (AudioBuffer){1, frameCount * (UInt32)sizeof(float), buffers->right};
    AudioUnitRenderActionFlags pullFlags = 0;
    AUAudioUnitStatus status = pullInputBlock(&pullFlags, timestamp, frameCount, 0, input);
    if (status != noErr) return status;

    UInt32 channels = outputData->mNumberBuffers < 2 ? outputData->mNumberBuffers : 2;
    for (UInt32 i = 0; i < channels; i++) {
      void *source = input->mBuffers[i].mData;
      if (outputData->mBuffers[i].mData == NULL) {
        outputData->mBuffers[i].mData = source;
      } else if (outputData->mBuffers[i].mData != source) {
        memcpy(outputData->mBuffers[i].mData, source, frameCount * sizeof(float));
      }
      outputData->mBuffers[i].mDataByteSize = frameCount * (UInt32)sizeof(float);
    }

    for (const AURenderEvent *event = realtimeEventListHead; event; event = event->head.next) {
      AURenderEventType type = event->head.eventType;
      if (type == AURenderEventParameter || type == AURenderEventParameterRamp) {
        ob_fx_set_param(fx, (uint32_t)event->parameter.parameterAddress, event->parameter.value);
      }
    }

    float *left = outputData->mBuffers[0].mData;
    float *right = channels > 1 ? outputData->mBuffers[1].mData : left;
    const ObClock *clock = buffers->transport ? ob_transport_clock(buffers->transport) : NULL;
    ob_fx_process(fx, left, right, frameCount, clock);
    *actionFlags &= ~kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
  };
}

/// Pulls the input into the buffers' scratch and binds it to the output, in place.
static AUAudioUnitStatus pullStereo(ObliqueBuffers *buffers, const AudioTimeStamp *timestamp,
                                    AUAudioFrameCount frameCount, AudioBufferList *outputData,
                                    AURenderPullInputBlock __unsafe_unretained pullInputBlock,
                                    float **left, float **right) OB_REALTIME {
  AudioBufferList *input = buffers->list;
  input->mNumberBuffers = 2;
  input->mBuffers[0] = (AudioBuffer){1, frameCount * (UInt32)sizeof(float), buffers->left};
  input->mBuffers[1] = (AudioBuffer){1, frameCount * (UInt32)sizeof(float), buffers->right};
  AudioUnitRenderActionFlags pullFlags = 0;
  AUAudioUnitStatus status = pullInputBlock(&pullFlags, timestamp, frameCount, 0, input);
  if (status != noErr) return status;
  UInt32 channels = outputData->mNumberBuffers < 2 ? outputData->mNumberBuffers : 2;
  for (UInt32 i = 0; i < channels; i++) {
    void *source = input->mBuffers[i].mData;
    if (outputData->mBuffers[i].mData == NULL) {
      outputData->mBuffers[i].mData = source;
    } else if (outputData->mBuffers[i].mData != source) {
      memcpy(outputData->mBuffers[i].mData, source, frameCount * sizeof(float));
    }
    outputData->mBuffers[i].mDataByteSize = frameCount * (UInt32)sizeof(float);
  }
  *left = outputData->mBuffers[0].mData;
  *right = channels > 1 ? outputData->mBuffers[1].mData : *left;
  return noErr;
}

AUInternalRenderBlock ObliqueMakeMasterRenderBlock(ObMaster *master, ObliqueBuffers *buffers) {
  return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *actionFlags, const AudioTimeStamp *timestamp,
                            AUAudioFrameCount frameCount, NSInteger outputBusNumber, AudioBufferList *outputData,
                            const AURenderEvent *realtimeEventListHead,
                            AURenderPullInputBlock __unsafe_unretained pullInputBlock) OB_REALTIME {
    (void)outputBusNumber;
    if (frameCount > buffers->maxFrames) return kAudioUnitErr_TooManyFramesToProcess;
    if (!pullInputBlock) return kAudioUnitErr_NoConnection;
    ObTransport *transport = buffers->transport;
    if (!transport) return kAudioUnitErr_Uninitialized;

    // The one place the transport moves on: before anything upstream renders this cycle.
    double sampleTime = (timestamp->mFlags & kAudioTimeStampSampleTimeValid) ? timestamp->mSampleTime : -1.0;
    const ObClock *clock = ob_transport_cycle(transport, sampleTime, frameCount);

    float *left = NULL;
    float *right = NULL;
    AUAudioUnitStatus status = pullStereo(buffers, timestamp, frameCount, outputData, pullInputBlock, &left, &right);
    if (status != noErr) return status;

    for (const AURenderEvent *event = realtimeEventListHead; event; event = event->head.next) {
      AURenderEventType type = event->head.eventType;
      if (type == AURenderEventParameter || type == AURenderEventParameterRamp) {
        ob_master_set_param(master, (uint32_t)event->parameter.parameterAddress, event->parameter.value);
      }
    }

    float *grooveLeft = NULL;
    float *grooveRight = NULL;
    float *duck = NULL;
    if (buffers->groove) {
      grooveLeft = buffers->grooveLeft;
      grooveRight = buffers->grooveRight;
      duck = buffers->duck;
      ob_groove_render(buffers->groove, grooveLeft, grooveRight, duck, frameCount, clock);
    }
    ob_master_process(master, left, right, grooveLeft, grooveRight, duck, frameCount, clock);
    *actionFlags &= ~kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
  };
}

OSStatus ObliqueCreateMIDIInputPort(MIDIClientRef client, CFStringRef name, ObRing *synthRing,
                                    ObRing *monitorRing, MIDIPortRef *outPort) {
  return MIDIInputPortCreateWithProtocol(client, name, kMIDIProtocol_1_0, outPort,
                                         ^(const MIDIEventList *list, void *refCon) OB_REALTIME {
    uint32_t source = (uint32_t)(uintptr_t)refCon & 0x1Fu;
    const MIDIEventPacket *packet = &list->packet[0];
    for (UInt32 p = 0; p < list->numPackets; p++) {
      UInt32 w = 0;
      while (w < packet->wordCount) {
        uint32_t word = packet->words[w];
        uint32_t type = word >> 28;
        if (type == 0x2) {
          uint32_t message = ob_pack(source, (word >> 16) & 0xFF, (word >> 8) & 0x7F, word & 0x7F);
          ob_ring_push(synthRing, message);
          if (monitorRing) ob_ring_push(monitorRing, message);
        }
        w += kUMPWordCount[type];
      }
      packet = MIDIEventPacketNext(packet);
    }
  });
}
