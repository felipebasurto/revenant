// Sound for the old Mac's speakers: what waits to be played, and how fast it is played. See sound.c.
#pragma once
#include <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

typedef struct Sound Sound;

/// `in` and `out` are frames per second; `wait` is how many seconds of sound to hold before playing.
Sound *_Nullable sound_create(double in, double out, double wait);
void sound_free(Sound *sound);
/// Interleaved stereo, from one thread. False when there is no room.
bool sound_write(Sound *sound, const int16_t *samples, uint32_t frames);
/// Nothing else comes for now: running out is not a gap.
void sound_end(Sound *sound);
/// From the thread that plays.
void sound_render(Sound *sound, float *left, float *right, uint32_t frames);
/// The same, as an output unit wants it. `quiet` plays silence instead, for tests.
void sound_set_quiet(Sound *sound, bool quiet);
OSStatus sound_callback(void *sound, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                        UInt32 bus, UInt32 frames, AudioBufferList *_Nullable buffers);
/// Seconds until what is written now gets played, the wait that would be used now, and how often it ran out.
double sound_ahead(Sound *sound);
double sound_wait(Sound *sound);
uint32_t sound_gaps(Sound *sound);

#pragma clang assume_nonnull end
