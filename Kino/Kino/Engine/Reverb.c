#include "Reverb.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { SLICE = 1024 };

struct KinoReverb {
    AudioUnit unit;
    double position;
    float input[2][SLICE];
    float output[2][SLICE];
};

static OSStatus feed(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus,
                     UInt32 frames, AudioBufferList *buffers) {
    KinoReverb *reverb = context;
    for (UInt32 c = 0; c < buffers->mNumberBuffers && c < 2; c++) {
        if (buffers->mBuffers[c].mData) memcpy(buffers->mBuffers[c].mData, reverb->input[c], frames * sizeof(float));
        else buffers->mBuffers[c].mData = reverb->input[c];
    }
    return noErr;
}

KinoReverb *kino_reverb_create(double rate) {
    AudioComponentDescription wanted = {kAudioUnitType_Effect, kAudioUnitSubType_Reverb2, kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent component = AudioComponentFindNext(NULL, &wanted);
    KinoReverb *reverb = calloc(1, sizeof(KinoReverb));
    if (!reverb || !component || AudioComponentInstanceNew(component, &reverb->unit) != noErr) {
        free(reverb);
        return NULL;
    }
    AudioStreamBasicDescription format = {
        .mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
        .mBytesPerPacket = 4, .mFramesPerPacket = 1, .mBytesPerFrame = 4, .mChannelsPerFrame = 2, .mBitsPerChannel = 32};
    AURenderCallbackStruct callback = {feed, reverb};
    UInt32 slice = SLICE;
    OSStatus failed = AudioUnitSetProperty(reverb->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, sizeof format);
    failed |= AudioUnitSetProperty(reverb->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, sizeof format);
    failed |= AudioUnitSetProperty(reverb->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &slice, sizeof slice);
    failed |= AudioUnitSetProperty(reverb->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof callback);
    failed |= AudioUnitInitialize(reverb->unit);
    if (failed) {
        kino_reverb_free(reverb);
        return NULL;
    }
    AudioUnitSetParameter(reverb->unit, kReverb2Param_DecayTimeAt0Hz, kAudioUnitScope_Global, 0, 3.4f, 0);
    AudioUnitSetParameter(reverb->unit, kReverb2Param_DecayTimeAtNyquist, kAudioUnitScope_Global, 0, 1.1f, 0);
    AudioUnitSetParameter(reverb->unit, kReverb2Param_MinDelayTime, kAudioUnitScope_Global, 0, 0.012f, 0);
    AudioUnitSetParameter(reverb->unit, kReverb2Param_MaxDelayTime, kAudioUnitScope_Global, 0, 0.065f, 0);
    kino_reverb_set(reverb, 0);
    return reverb;
}

void kino_reverb_free(KinoReverb *reverb) {
    if (!reverb) return;
    AudioUnitUninitialize(reverb->unit);
    AudioComponentInstanceDispose(reverb->unit);
    free(reverb);
}

void kino_reverb_reset(KinoReverb *reverb) { AudioUnitReset(reverb->unit, kAudioUnitScope_Global, 0); }

void kino_reverb_set(KinoReverb *reverb, float amount) {
    AudioUnitSetParameter(reverb->unit, kReverb2Param_DryWetMix, kAudioUnitScope_Global, 0, amount * 60, 0);
}

/// Rounds off the few peaks the reverb pushes past full scale, so they don't crackle.
static float soften(float value) {
    float size = fabsf(value);
    return size <= 0.9f ? value : copysignf(0.9f + 0.1f * tanhf((size - 0.9f) * 10), value);
}

void kino_reverb_process(KinoReverb *reverb, float *samples, int frames) {
    struct { AudioBufferList list; AudioBuffer second; } buffers;
    AudioBuffer *channel = buffers.list.mBuffers;
    while (frames > 0) {
        int count = frames < SLICE ? frames : SLICE;
        for (int i = 0; i < count; i++) {
            reverb->input[0][i] = samples[i * 2];
            reverb->input[1][i] = samples[i * 2 + 1];
        }
        buffers.list.mNumberBuffers = 2;
        for (int c = 0; c < 2; c++) channel[c] = (AudioBuffer){1, (UInt32)(count * sizeof(float)), reverb->output[c]};
        AudioTimeStamp time = {.mSampleTime = reverb->position, .mFlags = kAudioTimeStampSampleTimeValid};
        AudioUnitRenderActionFlags flags = 0;
        if (AudioUnitRender(reverb->unit, &flags, &time, 0, (UInt32)count, &buffers.list) != noErr) return;
        const float *left = channel[0].mData, *right = channel[1].mData;
        for (int i = 0; i < count; i++) {
            samples[i * 2] = soften(left[i]);
            samples[i * 2 + 1] = soften(right[i]);
        }
        reverb->position += count;
        samples += count * 2;
        frames -= count;
    }
}
