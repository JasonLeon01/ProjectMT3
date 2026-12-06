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

#include "MusicQueue.inl"

#include <SFML/Audio/AudioDevice.hpp>
#include <SFML/Audio/Emscripten/WebMusic.hpp>
#include <SFML/Audio/MiniaudioUtils.hpp>

#include <SFML/System/Err.hpp>

#include <emscripten.h>
#include <emscripten/eventloop.h>
#include <ostream>
#include <utility>

namespace sf::priv
{
namespace
{
constexpr unsigned int blockFrames = 2048;
constexpr double       lookahead   = 0.72; // Seconds on the AudioContext clock, not a delay before playback
constexpr int          refillMs    = 25;

std::uint64_t renderCursor(ma_sound& sound)
{
    std::uint64_t frame{};
    ma_sound_get_cursor_in_pcm_frames(&sound, &frame);
    return frame;
}
} // namespace

WebMusic::WebMusic(MiniaudioUtils::SoundBase& source) : m_source(source)
{
}

WebMusic::~WebMusic()
{
    close();
}

ma_engine* WebMusic::open(ma_engine* deviceEngine)
{
    const auto index = AudioDevice::getWebPlaybackDeviceIndex();
    if (!index || !deviceEngine)
        return deviceEngine;

    m_voice = sfmlMusicCreate(*index, static_cast<double>(AudioDevice::getGlobalVolume()) * 0.01);
    if (!m_voice)
        return deviceEngine;

    auto config               = ma_engine_config_init();
    config.noDevice           = MA_TRUE;
    config.channels           = ma_engine_get_channels(deviceEngine);
    config.sampleRate         = ma_engine_get_sample_rate(deviceEngine);
    config.periodSizeInFrames = 256; // Divides a queue block; no partially consumed graph output on seek
    auto engine               = std::make_unique<ma_engine>();
    if (const auto result = ma_engine_init(&config, engine.get()); result != MA_SUCCESS)
    {
        err() << "Failed to initialize Web music graph: " << ma_result_description(result) << std::endl;
        close();
        return deviceEngine;
    }
    m_engine = std::move(engine);
    m_pcm.resize(static_cast<std::size_t>(config.channels) * blockFrames);
    return m_engine.get();
}

void WebMusic::close()
{
    clear();
    if (m_voice)
        sfmlMusicDestroy(m_voice);
    m_voice = 0;
    if (m_engine)
        ma_engine_uninit(m_engine.get());
    m_engine.reset();
}

bool WebMusic::active() const
{
    return m_voice != 0;
}

void WebMusic::saveCursor()
{
    m_source.status = status();
    m_savedCursor   = cursor();
    if (active())
        m_source.savedSettings.volume = m_gain;
    m_source.savedSettings.playing = m_source.status == SoundSource::Status::Playing;
}

void WebMusic::restoreCursor()
{
    if (m_savedCursor)
    {
        ma_sound_seek_to_pcm_frame(&m_source.sound, *m_savedCursor);
        m_savedCursor.reset();
    }
    if (active())
    {
        // Apply user volume after the processor: fades must reach already scheduled PCM.
        ma_sound_set_volume(&m_source.sound, 1.f);
        setGain(m_source.savedSettings.volume);
        if (m_source.status == SoundSource::Status::Playing)
            start();
    }
}

void WebMusic::setGain(float gain)
{
    m_gain = gain;
    sfmlMusicGain(m_voice, static_cast<double>(gain));
}

float WebMusic::getGain() const
{
    return m_gain;
}

void WebMusic::setMasterGain(float gain)
{
    sfmlMusicMasterGain(static_cast<double>(gain));
}

void WebMusic::clear()
{
    if (m_timer)
    {
        emscripten_clear_timeout(*m_timer);
        m_timer.reset();
    }
    if (m_voice)
        sfmlMusicClear(m_voice);
    m_queue.clear();
    m_inputEndTime = 0;
    m_inputEnded   = false;
    m_finished     = false;
}

void WebMusic::start()
{
    // The caller may arm its processor after play() returns. Never invoke user DSP on the play() stack.
    schedule(0);
}

void WebMusic::schedule(int delayMs)
{
    if (!m_timer)
        m_timer = emscripten_set_timeout([](void* self) { static_cast<WebMusic*>(self)->pump(); }, delayMs, this);
}

SoundSource::Status WebMusic::status() const
{
    // The effect sees its input EOF during rendering; the application sees it on the audio clock.
    // A processor may keep generating output indefinitely after the source stops.
    if (m_inputEnded && (m_rendering || sfmlMusicNow(m_voice) >= m_inputEndTime))
        return SoundSource::Status::Stopped;
    if (m_finished && (m_queue.empty() || sfmlMusicNow(m_voice) >= m_queue.back().end))
        return SoundSource::Status::Stopped;
    return m_source.status;
}

std::uint64_t WebMusic::cursor() const
{
    if (m_rendering || m_queue.empty())
        return m_inputEnded ? 0 : renderCursor(m_source.sound);

    const double now = sfmlMusicNow(m_voice);
    if (m_inputEnded && now >= m_inputEndTime)
        return 0;
    for (const auto& block : m_queue)
    {
        if (now < block.start)
            return block.first;
        if (now >= block.end)
            continue;
        // A block can straddle several loop boundaries. Interpolate only within each actual read range.
        auto index = static_cast<std::uint64_t>(
            (now - block.start) / (block.end - block.start) * static_cast<double>(block.consumed));
        for (const auto& range : block.ranges)
        {
            if (index < range.count)
                return range.first + index;
            index -= range.count;
        }
        return block.last;
    }
    return m_finished ? 0 : m_queue.back().last;
}

void WebMusic::recordRead(std::uint64_t firstFrame, std::uint64_t frameCount)
{
    if (!m_rendering || !frameCount)
        return;
    auto& ranges = m_rendering->ranges;
    if (!ranges.empty() && ranges.back().first + ranges.back().count == firstFrame)
        ranges.back().count += frameCount;
    else
        ranges.push_back({firstFrame, frameCount});
    m_rendering->consumed += frameCount;
}

void WebMusic::recordEnd()
{
    m_inputEnded = true;
}

void WebMusic::recordEffectOutput(unsigned int frames)
{
    m_effectOutput |= frames != 0;
}

void WebMusic::syncListener()
{
    // Copy the device listener before rendering new blocks, including its clamped cone values.
    auto*      device = AudioDevice::getEngine();
    auto*      engine = m_engine.get();
    const auto p      = ma_engine_listener_get_position(device, 0);
    const auto d      = ma_engine_listener_get_direction(device, 0);
    const auto v      = ma_engine_listener_get_velocity(device, 0);
    const auto u      = ma_engine_listener_get_world_up(device, 0);
    float      inner{};
    float      outer{};
    float      gain{};
    ma_engine_listener_get_cone(device, 0, &inner, &outer, &gain);
    ma_engine_listener_set_position(engine, 0, p.x, p.y, p.z);
    ma_engine_listener_set_direction(engine, 0, d.x, d.y, d.z);
    ma_engine_listener_set_velocity(engine, 0, v.x, v.y, v.z);
    ma_engine_listener_set_world_up(engine, 0, u.x, u.y, u.z);
    ma_engine_listener_set_cone(engine, 0, inner, outer, gain);
}

void WebMusic::pump()
{
    m_timer.reset();
    const double now = sfmlMusicNow(m_voice);
    while (!m_queue.empty() && m_queue.front().end <= now)
        m_queue.pop_front();

    // A fixed deadline also bounds work if a slow decoder cannot keep pace with the device.
    const double deadline = now + lookahead;
    const auto   channels = ma_engine_get_channels(m_engine.get());
    const auto   rate     = ma_engine_get_sample_rate(m_engine.get());
    syncListener();
    while (!m_finished && (m_queue.empty() || m_queue.back().end < deadline))
    {
        const bool readingInput = !m_inputEnded;
        Block      block;
        block.first    = renderCursor(m_source.sound);
        m_rendering    = &block;
        m_effectOutput = false;
        std::uint64_t frames{};
        const auto    result = ma_engine_read_pcm_frames(m_engine.get(), m_pcm.data(), blockFrames, &frames);
        m_rendering          = nullptr;
        block.last           = renderCursor(m_source.sound);
        if (result != MA_SUCCESS)
        {
            err() << "Failed to render Web music: " << ma_result_description(result) << std::endl;
            m_finished = true;
            break;
        }
        if (m_inputEnded && !m_effectOutput && !block.consumed)
        {
            m_finished = true;
            break;
        }
        if (!frames)
            break;
        block.start = sfmlMusicPush(m_voice,
                                    m_pcm.data(),
                                    static_cast<int>(frames),
                                    static_cast<int>(channels),
                                    static_cast<int>(rate));
        if (block.start < 0)
        {
            err() << "Failed to schedule Web music" << std::endl;
            m_finished = true;
            break;
        }
        block.end = block.start + static_cast<double>(frames) / rate;
        if (readingInput)
            m_inputEndTime = block.end;
        m_queue.push_back(std::move(block));
    }
    if (m_finished && m_queue.empty())
    {
        ma_sound_stop(&m_source.sound);
        ma_sound_seek_to_pcm_frame(&m_source.sound, 0);
        m_source.status = SoundSource::Status::Stopped;
        clear();
        return;
    }
    schedule(refillMs);
}
} // namespace sf::priv
