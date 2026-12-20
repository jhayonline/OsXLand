#ifndef KINO_REVERB_H
#define KINO_REVERB_H
#include <AudioToolbox/AudioToolbox.h>

typedef struct KinoReverb KinoReverb;

/// Apple's reverb effect, fed interleaved stereo float.
KinoReverb *kino_reverb_create(double rate);
void kino_reverb_free(KinoReverb *reverb);
void kino_reverb_reset(KinoReverb *reverb);
/// 0 is dry, 1 is the most Kino offers.
void kino_reverb_set(KinoReverb *reverb, float amount);
void kino_reverb_process(KinoReverb *reverb, float *samples, int frames);

#endif
