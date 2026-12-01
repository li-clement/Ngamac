/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include <drivers/audio/backend/sdl2/audio_sdl2.h>
#include <drivers/audio/backend/sdl2/stream_sdl2.h>

#include <common/log.h>

#include <SDL.h>

namespace eka2l1::drivers {
    sdl2_audio_driver::sdl2_audio_driver(const std::uint32_t initial_master_volume,
        const player_type preferred_midi_backend)
        : audio_driver(initial_master_volume, preferred_midi_backend) {
        if ((SDL_WasInit(SDL_INIT_AUDIO) & SDL_INIT_AUDIO) == 0) {
            if (SDL_InitSubSystem(SDL_INIT_AUDIO) != 0) {
                LOG_ERROR(DRIVER_AUD, "Failed to initialize SDL2 audio subsystem: {}", SDL_GetError());
            }
        }
    }

    sdl2_audio_driver::~sdl2_audio_driver() = default;

    std::unique_ptr<audio_output_stream> sdl2_audio_driver::new_output_stream(const std::uint32_t sample_rate,
        const std::uint8_t channels, data_callback callback) {
        return std::make_unique<sdl2_audio_output_stream>(this, sample_rate, channels, std::move(callback));
    }

    std::unique_ptr<audio_input_stream> sdl2_audio_driver::new_input_stream(const std::uint32_t sample_rate,
        const std::uint8_t channels, data_callback callback) {
        return std::make_unique<sdl2_audio_input_stream>(this, sample_rate, channels, std::move(callback));
    }

    std::uint32_t sdl2_audio_driver::native_sample_rate() {
        return 48000;
    }
}
