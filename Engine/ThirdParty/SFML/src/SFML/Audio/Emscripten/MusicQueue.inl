////////////////////////////////////////////////////////////
//
// SFML - Simple and Fast Multimedia Library
// Copyright (C) 2007-2026 Laurent Gomila (laurent@sfml-dev.org)
//
// This software is provided 'as-is', without any express or implied warranty.
// In no event will the authors be held liable for any damages arising from the use of this software.
//
// Permission is granted to anyone to use this software for any purpose,
// including commercial applications, and to alter it and redistribute it freely,
// subject to the following restrictions:
//
// 1. The origin of this software must not be misrepresented;
//    you must not claim that you wrote the original software.
//    If you use this software in a product, an acknowledgment
//    in the product documentation would be appreciated but is not required.
//
// 2. Altered source versions must be plainly marked as such,
//    and must not be misrepresented as being the original software.
//
// 3. This notice may not be removed or altered from any source distribution.
//
////////////////////////////////////////////////////////////

#include <emscripten/em_js.h>

// clang-format off
EM_JS(int, sfmlMusicCreate, (int deviceIndex, double masterGain), {
    const device = window.miniaudio && window.miniaudio.get_device_by_index(deviceIndex);
    if (!device || device.destroyed || !device.webaudio || device.webaudio.state === 'closed') return 0;

    const context = device.webaudio;
    const gain = context.createGain();
    gain.gain.value = masterGain;
    gain.connect(context.destination);
    const voices = Module.sfmlMusicVoices || (Module.sfmlMusicVoices = []);
    let index = voices.indexOf(null);
    if (index < 0) index = voices.length;
    voices[index] = {
        context, gain, masterGain, volume: 1, end: 0, nodes: new Set(),
        clear() {
            for (const source of this.nodes) {
                source.onended = null;
                source.stop();
                source.disconnect();
            }
            this.nodes.clear();
            this.end = 0;
        }
    };
    return index + 1;
});

EM_JS(double, sfmlMusicNow, (int voice), {
    return Module.sfmlMusicVoices[voice - 1].context.currentTime;
});

EM_JS(double, sfmlMusicPush, (int voice, const float* pcm, int frames, int channels, int rate), {
    const stream = Module.sfmlMusicVoices[voice - 1];
    const context = stream.context;
    if (context.state === 'closed') return -1;

    const buffer = context.createBuffer(channels, frames, rate);
    const samples = HEAPF32;
    const begin = pcm >>> 2;
    for (let c = 0; c < channels; ++c) {
        const output = buffer.getChannelData(c);
        for (let i = 0; i < frames; ++i) output[i] = samples[begin + i * channels + c];
    }

    const source = context.createBufferSource();
    source.buffer = buffer;
    source.connect(stream.gain);
    source.onended = () => {
        stream.nodes.delete(source);
        source.disconnect();
    };
    const now = context.currentTime;
    // After an underrun, start at a future render quantum rather than in the past.
    const start = stream.end > now ? stream.end : now + 128 / context.sampleRate;
    source.start(start);
    stream.nodes.add(source);
    stream.end = start + buffer.duration;
    return start;
});

EM_JS(void, sfmlMusicClear, (int voice), {
    Module.sfmlMusicVoices[voice - 1].clear();
});

EM_JS(void, sfmlMusicDestroy, (int voice), {
    const voices = Module.sfmlMusicVoices;
    const stream = voices[voice - 1];
    stream.clear();
    stream.gain.disconnect();
    voices[voice - 1] = null;
});

EM_JS(void, sfmlMusicGain, (int voice, double linear), {
    const stream = Module.sfmlMusicVoices[voice - 1];
    stream.volume = linear;
    stream.gain.gain.value = stream.masterGain * linear;
});

EM_JS(void, sfmlMusicMasterGain, (double linear), {
    if (Module.sfmlMusicVoices) {
        for (const stream of Module.sfmlMusicVoices) {
            if (stream) {
                stream.masterGain = linear;
                stream.gain.gain.value = linear * stream.volume;
            }
        }
    }
});
// clang-format on
