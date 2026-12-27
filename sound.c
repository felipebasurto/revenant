// The network delivers sound in fits and starts, and the clocks of two Macs never agree: one plays a little faster
// than the other sends. So some sound always waits here, and it is played up to 0.2 % faster or slower to keep that
// amount steady. More waits after running out, less after a long time with some to spare. Far too much, as when the
// network was stuck and then delivers everything, is skipped.
// One thread writes and another plays, without locks: the one that plays must never wait.
#include "sound.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { FRAMES = 1 << 16, TAPS = 64, PHASES = 256, RESERVE = 64 };

struct Sound {
    int16_t data[(FRAMES + TAPS) * 2];      // the first frames again at the end, so that the filter never wraps
    float filter[PHASES + 1][TAPS];
    double in, out;
    _Atomic uint64_t written;
    _Atomic uint64_t played;                // whole part of `position`
    _Atomic bool ended;
    _Atomic uint32_t gaps;
    _Atomic double wait;                    // frames
    bool quiet;
    // Only for the thread that plays:
    double position, bend, sum;
    double lowest, low;                     // spare frames since `wait` changed, and level in this second
    uint32_t count;                         // frames in `sum`, up to a second
    uint32_t steady;                        // seconds since `wait` changed
    bool playing, late;
};

static double bessel(double x) {
    double sum = 1, term = 1;
    for (int n = 1; n < 40; n++) { term *= x / (2 * n) * (x / (2 * n)); sum += term; }
    return sum;
}

Sound *sound_create(double in, double out, double wait) {
    Sound *s = calloc(1, sizeof(Sound));
    if (!s) return NULL;
    s->in = in;
    s->out = out;
    atomic_init(&s->wait, wait * in);
    atomic_init(&s->written, FRAMES);
    atomic_init(&s->played, FRAMES);
    s->position = FRAMES;
    s->lowest = s->low = INFINITY;
    // Windowed sinc: whatever the slower of both rates cannot carry is removed.
    double cutoff = fmin(1, out / in) * 0.95;
    for (int phase = 0; phase <= PHASES; phase++) {
        double sum = 0;
        for (int tap = 0; tap < TAPS; tap++) {
            double t = tap - (TAPS / 2 - 1) - (double)phase / PHASES, x = M_PI * cutoff * t, edge = 2 * t / TAPS;
            double value = (fabs(x) < 1e-9 ? 1 : sin(x) / x) * bessel(8 * sqrt(fmax(0, 1 - edge * edge)));
            s->filter[phase][tap] = (float)value;
            sum += value;
        }
        for (int tap = 0; tap < TAPS; tap++) s->filter[phase][tap] /= (float)sum;
    }
    return s;
}

void sound_free(Sound *s) { free(s); }
void sound_set_quiet(Sound *s, bool quiet) { s->quiet = quiet; }
void sound_end(Sound *s) { atomic_store(&s->ended, true); }
double sound_wait(Sound *s) { return atomic_load(&s->wait) / s->in; }
uint32_t sound_gaps(Sound *s) { return atomic_load(&s->gaps); }

double sound_ahead(Sound *s) {
    return (double)(atomic_load(&s->written) - atomic_load(&s->played)) / s->in;
}

bool sound_write(Sound *s, const int16_t *samples, uint32_t frames) {
    uint64_t written = atomic_load_explicit(&s->written, memory_order_relaxed);
    if (written + frames - atomic_load_explicit(&s->played, memory_order_acquire) > FRAMES - 2 * TAPS) return false;
    for (uint32_t i = 0; i < frames; i++) {
        uint64_t at = (written + i) % FRAMES;
        memcpy(&s->data[at * 2], &samples[i * 2], 4);
        if (at < TAPS) memcpy(&s->data[(at + FRAMES) * 2], &samples[i * 2], 4);
    }
    atomic_store(&s->ended, false);
    atomic_store_explicit(&s->written, written + frames, memory_order_release);
    return true;
}

/// Once a second: keep `wait` frames waiting, and find out whether fewer would do.
static void adjust(Sound *s) {
    double wait = atomic_load(&s->wait), off = (s->sum / s->count - wait) / s->in;
    s->bend = fmax(-0.002, fmin(0.002, off * 0.05));
    s->late = s->low > wait + 0.05 * s->in;
    s->low = INFINITY;
    s->sum = s->count = 0;
    if (++s->steady < 60) return;
    // Part of what nobody needed in a whole minute: a wait too short is heard, one too long is not.
    double spare = s->lowest - 0.02 * s->in;
    if (spare > 0) atomic_store(&s->wait, fmax(0.015 * s->in, wait - spare / 4));
    s->steady = 0;
    s->lowest = INFINITY;
}

void sound_render(Sound *s, float *left, float *right, uint32_t frames) {
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    uint64_t written = atomic_load_explicit(&s->written, memory_order_acquire);
    double wait = atomic_load(&s->wait), level = written - s->position;
    double step = s->in / s->out * (1 + s->bend), needed = frames * step + TAPS / 2 + RESERVE;
    float gain = 1, slope = 0;
    if (!s->playing) {
        if (level < fmax(wait, needed)) return;
        // Playing what is late already would delay all that follows.
        if (level > wait + 0.02 * s->in) s->position = written - fmax(wait, needed);
        level = written - s->position;
        s->playing = true;
        gain = 0;
        slope = 1.0f / frames;
    } else if (s->late && level >= needed) {
        slope = -1.0f / frames;     // the next time it starts where it should
        s->playing = false;
    } else if (level < needed) {
        // Fade out with what is left, instead of a click.
        uint32_t left = (uint32_t)fmax(0, (level - TAPS / 2 - 1) / step);
        frames = left < frames ? left : frames;
        slope = -1.0f / (frames ? frames : 1);
        s->playing = false;
        if (!atomic_load(&s->ended)) {
            atomic_fetch_add(&s->gaps, 1);
            atomic_store(&s->wait, fmin(0.25 * s->in, wait + 0.02 * s->in));
        }
    }
    double position = s->position;
    for (uint32_t i = 0; i < frames; i++) {
        uint64_t whole = (uint64_t)position;
        float phase = (float)(position - whole) * PHASES;
        int row = (int)phase;
        float between = phase - row, l = 0, r = 0;
        const float *a = s->filter[row], *b = s->filter[row + 1 > PHASES ? PHASES : row + 1];
        const int16_t *data = &s->data[(whole - (TAPS / 2 - 1)) % FRAMES * 2];
        for (int tap = 0; tap < TAPS; tap++) {
            float weight = a[tap] + between * (b[tap] - a[tap]);
            l += weight * data[tap * 2];
            r += weight * data[tap * 2 + 1];
        }
        left[i] = l * gain / 32768;
        right[i] = r * gain / 32768;
        gain += slope;
        position += step;
    }
    s->position = position;
    atomic_store_explicit(&s->played, (uint64_t)position, memory_order_release);
    if (!s->playing) {
        s->late = false;
        s->lowest = s->low = INFINITY;
        s->sum = s->count = s->steady = 0;
        return;
    }
    s->low = fmin(s->low, level);
    s->lowest = fmin(s->lowest, level - needed);
    s->sum += level * frames;
    s->count += frames;
    if (s->count >= s->out) adjust(s);
}

OSStatus sound_callback(void *sound, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                        UInt32 bus, UInt32 frames, AudioBufferList *buffers) {
    sound_render(sound, buffers->mBuffers[0].mData, buffers->mBuffers[1].mData, frames);
    if (((Sound *)sound)->quiet)
        for (UInt32 n = 0; n < 2; n++) memset(buffers->mBuffers[n].mData, 0, frames * sizeof(float));
    return noErr;
}
