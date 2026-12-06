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

#pragma once

#include <SFML/Audio/SoundSource.hpp>

#include <miniaudio.h>

#include <deque>
#include <memory>
#include <optional>
#include <vector>

#include <cstdint>

namespace sf::priv
{
namespace MiniaudioUtils
{
struct SoundBase;
}

// A single Music's offline render graph and its queue on the device's Web Audio clock.
class WebMusic
{
public:
    explicit WebMusic(MiniaudioUtils::SoundBase& source);
    ~WebMusic();

    ma_engine* open(ma_engine* deviceEngine);
    void       close();
    void       saveCursor();
    void       restoreCursor();

    [[nodiscard]] bool                active() const;
    [[nodiscard]] SoundSource::Status status() const;
    [[nodiscard]] std::uint64_t       cursor() const;
    void                              clear();
    void                              start();

    void recordRead(std::uint64_t firstFrame, std::uint64_t frameCount);
    void recordEnd();
    void recordEffectOutput(unsigned int frames);

    void                setGain(float gain);
    [[nodiscard]] float getGain() const;
    static void         setMasterGain(float gain);

private:
    struct SourceRange
    {
        std::uint64_t first;
        std::uint64_t count;
    };

    struct Block
    {
        double                   start{};
        double                   end{};
        std::uint64_t            first{};
        std::uint64_t            last{};
        std::uint64_t            consumed{};
        std::vector<SourceRange> ranges;
    };

    void schedule(int delayMs);
    void pump();
    void syncListener();

    MiniaudioUtils::SoundBase&   m_source;
    std::unique_ptr<ma_engine>   m_engine;
    std::optional<std::uint64_t> m_savedCursor;
    std::vector<float>           m_pcm;
    std::deque<Block>            m_queue;
    Block*                       m_rendering{};
    std::optional<long>          m_timer;
    int                          m_voice{};
    float                        m_gain{1.f};
    double m_inputEndTime{}; //!< Audible end of the last block rendered from the source, excluding subsequent effect tails
    bool m_inputEnded{};
    bool m_effectOutput{};
    bool m_finished{};
};
} // namespace sf::priv
