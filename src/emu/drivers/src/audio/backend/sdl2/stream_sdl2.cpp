/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include <drivers/audio/audio.h>
#include <drivers/audio/backend/sdl2/stream_sdl2.h>

#include <common/log.h>
#include <common/thread.h>

#include <algorithm>
#include <cstring>

namespace eka2l1::drivers {
    void sdl2_audio_output_stream::audio_callback_trampoline(void *userdata, Uint8 *stream, int len) {
        auto *self = reinterpret_cast<sdl2_audio_output_stream *>(userdata);
        if (!self || !stream || len <= 0) {
            return;
        }

        const std::size_t bytes_per_frame = static_cast<std::size_t>(self->channels) * sizeof(std::int16_t);
        if (bytes_per_frame == 0) {
            std::memset(stream, 0, static_cast<std::size_t>(len));
            return;
        }

        const std::size_t frames = static_cast<std::size_t>(len) / bytes_per_frame;
        thread_local bool qos_configured = false;
        if (!qos_configured) {
            common::set_thread_priority(common::thread_priority_very_high);
            qos_configured = true;
        }
        self->fill_buffer(reinterpret_cast<std::int16_t *>(stream), frames);
    }

    sdl2_audio_output_stream::sdl2_audio_output_stream(audio_driver *driver, const std::uint32_t sample_rate,
        const std::uint8_t channels, data_callback callback)
        : audio_output_stream(driver, sample_rate, channels)
        , callback_(std::move(callback)) {
        SDL_AudioSpec desired{};
        SDL_AudioSpec obtained{};
        const std::uint32_t target_rate = sample_rate ? sample_rate : 48000;
        desired.freq = static_cast<int>(target_rate);
        desired.format = AUDIO_S16LSB;
        desired.channels = channels ? channels : 2;

        // 按采样率缩放缓冲区大小（目标约 15~20ms），避免 8kHz/16kHz 下固定 1024 帧造成过大延迟与抖动
        Uint16 buf_samples = 256;
        if (target_rate >= 44100) {
            buf_samples = 512;
        } else if (target_rate <= 12000) {
            buf_samples = 128;
        }
        desired.samples = buf_samples;
        desired.callback = &sdl2_audio_output_stream::audio_callback_trampoline;
        desired.userdata = this;

        // Disallow format/rate/channel changes so SDL handles resampling if the host device differs.
        device_id_ = SDL_OpenAudioDevice(nullptr, 0, &desired, &obtained, 0);
        if (device_id_ == 0) {
            LOG_ERROR(DRIVER_AUD, "SDL_OpenAudioDevice failed ({}Hz, {}ch): {}", sample_rate, channels, SDL_GetError());
        }
    }

    sdl2_audio_output_stream::~sdl2_audio_output_stream() {
        stop();
        if (device_id_ != 0) {
            SDL_CloseAudioDevice(device_id_);
            device_id_ = 0;
        }
    }

    void sdl2_audio_output_stream::fill_buffer(std::int16_t *out, std::size_t frames) {
        const std::size_t total_samples = frames * channels;
        if (!playing_.load(std::memory_order_acquire) || pausing_.load(std::memory_order_acquire)
            || (driver_ && driver_->suspending())) {
            std::memset(out, 0, total_samples * sizeof(std::int16_t));
            return;
        }

        if (draining_.load(std::memory_order_acquire)) {
            std::memset(out, 0, total_samples * sizeof(std::int16_t));
            if (!drained_.exchange(true, std::memory_order_acq_rel) && drained_callback_) {
                try {
                    drained_callback_();
                } catch (...) {
                }
            }
            return;
        }

        std::size_t got = 0;
        try {
            if (callback_) {
                got = callback_(out, frames);
            }
        } catch (...) {
            got = 0;
        }

        if (got > frames) {
            got = frames;
        }

        if (got < frames) {
            std::memset(out + got * channels, 0, (frames - got) * channels * sizeof(std::int16_t));
            if (got == 0) {
                draining_.store(true, std::memory_order_release);
            }
        }

        const float master = driver_ ? (static_cast<float>(driver_->master_volume()) / 100.0f) : 1.0f;
        const float gain = volume_.load(std::memory_order_relaxed) * master;
        if (gain != 1.0f && got > 0) {
            const std::size_t samples = got * channels;
            for (std::size_t i = 0; i < samples; ++i) {
                const float scaled = static_cast<float>(out[i]) * gain;
                out[i] = static_cast<std::int16_t>(std::clamp(scaled, -32768.0f, 32767.0f));
            }
        }

        played_frames_.fetch_add(static_cast<std::uint64_t>(got), std::memory_order_relaxed);
    }

    bool sdl2_audio_output_stream::start() {
        if (device_id_ == 0) {
            return false;
        }

        if (pausing_.load(std::memory_order_acquire)) {
            pausing_.store(false, std::memory_order_release);
            return true;
        }

        if (playing_.load(std::memory_order_acquire)) {
            return true;
        }

        SDL_LockAudioDevice(device_id_);
        draining_.store(false, std::memory_order_release);
        drained_.store(false, std::memory_order_release);
        played_frames_.store(0, std::memory_order_release);
        playing_.store(true, std::memory_order_release);
        SDL_UnlockAudioDevice(device_id_);

        SDL_PauseAudioDevice(device_id_, 0);
        return true;
    }

    bool sdl2_audio_output_stream::stop() {
        if (device_id_ == 0) {
            return true;
        }

        SDL_PauseAudioDevice(device_id_, 1);
        SDL_LockAudioDevice(device_id_);
        playing_.store(false, std::memory_order_release);
        pausing_.store(false, std::memory_order_release);
        draining_.store(false, std::memory_order_release);
        drained_.store(false, std::memory_order_release);
        SDL_UnlockAudioDevice(device_id_);
        return true;
    }

    void sdl2_audio_output_stream::pause() {
        pausing_.store(true, std::memory_order_release);
    }

    bool sdl2_audio_output_stream::is_playing() {
        return playing_.load(std::memory_order_acquire);
    }

    bool sdl2_audio_output_stream::is_pausing() {
        return pausing_.load(std::memory_order_acquire);
    }

    bool sdl2_audio_output_stream::set_volume(const float volume) {
        volume_.store(std::clamp(volume, 0.0f, 2.0f), std::memory_order_relaxed);
        return true;
    }

    float sdl2_audio_output_stream::get_volume() const {
        return volume_.load(std::memory_order_relaxed);
    }

    bool sdl2_audio_output_stream::current_frame_position(std::uint64_t *pos) {
        if (!pos) {
            return false;
        }
        *pos = played_frames_.load(std::memory_order_relaxed);
        return true;
    }

    sdl2_audio_input_stream::sdl2_audio_input_stream(audio_driver *driver, const std::uint32_t sample_rate,
        const std::uint8_t channels, data_callback /*callback*/)
        : audio_input_stream(driver, sample_rate, channels) {
    }

    bool sdl2_audio_input_stream::start() {
        recording_ = true;
        return true;
    }

    bool sdl2_audio_input_stream::stop() {
        recording_ = false;
        return true;
    }

    bool sdl2_audio_input_stream::is_recording() {
        return recording_;
    }

    bool sdl2_audio_input_stream::current_frame_position(std::uint64_t *pos) {
        if (pos) {
            *pos = 0;
        }
        return true;
    }
}
