#include "c.h"
#include <SDL3/SDL_audio.h>
#include <SDL3/SDL_hints.h>
#include <SDL3/SDL_init.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <iterator>

namespace {
constexpr int rate = 24000;
constexpr int beat = rate * 3 / 4; // 80 beats per minute
struct Frame { float left, right; };
Frame score[64 * beat]{};
SDL_AudioStream *stream;
std::atomic<int> targetVolume{0};

// Let each release spill over the loop boundary, including the last chord.
void note(int start, int key, int length, float level, float pan, bool bell) {
    const double step = 6.283185307179586 * 440 * std::exp2((key - 69) / 12.0) / rate;
    for (int i = 0; i < length; ++i) {
        const double phase = step * i;
        const float t = float(i) / length;
        const float envelope = bell ? std::min(1.f, i / 600.f) * std::pow(1.f - t, 4.f)
                                    : std::sin(3.14159265f * t) * std::sin(3.14159265f * t);
        const float tone = std::sin(phase) + (bell ? 0.24 * std::sin(phase * 2.01)
                                                   : 0.32 * std::sin(phase * 1.003));
        auto &frame = score[(start + i) % std::size(score)];
        frame.left += level * envelope * tone * (1 - pan);
        frame.right += level * envelope * tone * (1 + pan);
    }
}

void compose() {
    // Slow, staggered strings under paired signal chimes. Pitches are MIDI notes.
    constexpr int chords[][4] = {
        {38, 57, 61, 66}, {45, 56, 59, 64}, {47, 54, 57, 62}, {43, 50, 59, 64},
        {42, 52, 57, 61}, {47, 54, 62, 66}, {43, 55, 59, 62}, {45, 52, 59, 62},
    };
    constexpr int melody[][3] = {
        {69, 76, 73}, {71, 0, 69}, {66, 69, 74}, {71, 0, 0},
        {64, 69, 73}, {74, 78, 0}, {76, 74, 71}, {69, 0, 64},
    };
    constexpr int offsets[] = {0, 3, 9}; // half beats
    for (int bar = 0; bar < 8; ++bar) {
        const int start = bar * 8 * beat;
        for (int v = 0; v < 4; ++v)
            note(start + v * beat / 3, chords[bar][v], 12 * beat, v ? .065f : .12f,
                 v == 0 ? 0.f : (v - 2) * .3f, false);
        for (int n = 0; n < 3; ++n) {
            if (!melody[bar][n]) continue;
            const int at = start + offsets[n] * beat / 2;
            const float pan = n == 1 ? .22f : -.22f;
            note(at, melody[bar][n], 5 * beat, .105f, pan, true);
            note(at + 3 * beat / 4, melody[bar][n], 5 * beat, .027f, -pan, true);
        }
    }
}

void SDLCALL play(void *, SDL_AudioStream *audio, int bytes, int) {
    static size_t cursor = 0;
    static float gain = 0;
    const float target = targetVolume.load() / 100.f;
    Frame buffer[512];
    while (bytes > 0) {
        const int count = std::min(512, bytes / int(sizeof(Frame)));
        if (!count) break;
        for (int i = 0; i < count; ++i) {
            // Ramp even a full-scale mute over 20 ms to avoid clicks.
            gain += std::clamp(target - gain, -1.f / 480, 1.f / 480);
            const auto sample = score[cursor];
            cursor = (cursor + 1) % std::size(score);
            buffer[i] = {sample.left * gain, sample.right * gain};
        }
        if (!SDL_PutAudioStreamData(audio, buffer, count * sizeof(Frame))) return;
        bytes -= count * sizeof(Frame);
    }
}
}

bool musicInit() {
    // GLFW owns the event loop, so SDL quit events would swallow SIGTERM.
    SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");
    if (!SDL_InitSubSystem(SDL_INIT_AUDIO)) return false;
    const SDL_AudioSpec spec{SDL_AUDIO_F32, 2, rate};
    stream = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, play, nullptr);
    if (!stream) return false;
    compose();
    return SDL_ResumeAudioStreamDevice(stream);
}

void musicVolume(int volume) { targetVolume.store(volume); }

void musicShutdown() {
    if (stream) SDL_DestroyAudioStream(stream);
    SDL_Quit();
}
