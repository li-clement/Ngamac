/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#include <drivers/audio/stream.h>

#include <SDL.h>

#include <atomic>
#include <cstdint>
#include <mutex>

namespace eka2l1::drivers {
    struct sdl2_audio_output_stream : public audio_output_stream {
    private:
        SDL_AudioDeviceID device_id_ = 0;
        data_callback callback_;

        std::atomic<bool> playing_{ false };
        std::atomic<bool> pausing_{ false };
        std::atomic<bool> draining_{ false };
        std::atomic<bool> drained_{ false };
        std::atomic<float> volume_{ 1.0f };
        std::atomic<std::uint64_t> played_frames_{ 0 };

        static void audio_callback_trampoline(void *userdata, Uint8 *stream, int len);
        void fill_buffer(std::int16_t *out, std::size_t frames);

    public:
        explicit sdl2_audio_output_stream(audio_driver *driver, const std::uint32_t sample_rate,
            const std::uint8_t channels, data_callback callback);
        ~sdl2_audio_output_stream() override;

        bool start() override;
        bool stop() override;
        void pause() override;

        bool is_playing() override;
        bool is_pausing() override;

        bool set_volume(const float volume) override;
        float get_volume() const override;

        bool current_frame_position(std::uint64_t *pos) override;
    };

    struct sdl2_audio_input_stream : public audio_input_stream {
    private:
        bool recording_ = false;

    public:
        explicit sdl2_audio_input_stream(audio_driver *driver, const std::uint32_t sample_rate,
            const std::uint8_t channels, data_callback callback);
        ~sdl2_audio_input_stream() override = default;

        bool start() override;
        bool stop() override;
        bool is_recording() override;
        bool current_frame_position(std::uint64_t *pos) override;
    };
}
