/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#include "macos_menu.h"
#include "overlay_ui.h"

#include <common/sync.h>
#include <config/app_settings.h>
#include <config/config.h>
#include <drivers/audio/audio.h>
#include <drivers/graphics/graphics.h>
#include <drivers/sensor/sensor.h>
#include <system/epoc.h>

#include <SDL.h>

#include <atomic>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace eka2l1 {
    class window_server;
    class applist_server;
    namespace epoc {
        struct screen;
    }
}

namespace eka2l1::sdl_frontend {
    struct launch_options {
        std::string data_dir;
        std::string rom_path;
        std::string mmc_path;
        std::string auto_launch_app;
        std::string cpu_backend;
        std::string graphics_backend;
        bool fullscreen = false;
        int window_width = 1280;
        int window_height = 720;
        int test_seconds = 0;
    };

    class app {
    public:
        explicit app(launch_options opts);
        ~app();

        int run();

    private:
        enum class ui_mode {
            menu,
            game,
            numpad
        };

        launch_options opts_;

        SDL_Window *window_ = nullptr;
        SDL_GLContext gl_context_ = nullptr;
        SDL_MetalView metal_view_ = nullptr;
        bool use_metal_ = false;
        bool sdl_initialized_ = false;
        bool device_booted_ = false;
        SDL_GameController *controller_ = nullptr;

        config::state conf_;
        std::unique_ptr<config::app_settings> app_settings_;
        std::unique_ptr<eka2l1::system> symsys_;
        std::unique_ptr<drivers::graphics_driver> graphics_driver_;
        drivers::audio_driver_instance audio_driver_;
        std::unique_ptr<drivers::sensor_driver> sensor_driver_;

        window_server *winserv_ = nullptr;
        applist_server *alserv_ = nullptr;
        std::size_t system_reset_cbh_ = 0;

        std::thread graphics_thread_;
        std::thread os_thread_;
        common::event graphics_init_done_;
        int present_status_ = 0;

        std::atomic<bool> quit_{ false };
        std::atomic<bool> app_running_{ false };
        std::atomic<menu_action> pending_menu_action_{ menu_action::none };
        std::atomic<int> fb_width_{ 1280 };
        std::atomic<int> fb_height_{ 720 };
        std::atomic<std::uint64_t> rendered_frames_{ 0 };
        std::atomic<std::uint64_t> game_frames_{ 0 };

        std::mutex ui_mutex_;
        ui_mode mode_ = ui_mode::menu;
        overlay_ui overlay_;
        drivers::handle overlay_tex_ = 0;
        std::vector<app_list_entry> apps_;
        int selected_app_ = 0;
        int numpad_cursor_ = 4; // '5'
        bool show_system_apps_ = false;
        std::string device_label_ = "NONE";
        std::string mmc_label_ = "NONE";
        std::string status_message_;

        bool stick_up_ = false;
        bool stick_down_ = false;
        bool stick_left_ = false;
        bool stick_right_ = false;

        bool init_sdl();
        void shutdown_sdl();
        bool init_emulator();
        void shutdown_emulator();

        void auto_discover_paths();
        void load_saved_paths();
        void save_paths() const;
        bool install_rom_if_needed();
        bool install_rom_from_file(const std::string &rom_path, const std::string &rpkg_path = {});
        bool install_firmware_from_path(const std::string &path);
        void boot_device_if_ready();
        void handle_pending_menu_action();
        void mount_mmc_if_available();
        void mount_mmc_path(const std::string &mmc_dir);
        void refresh_app_list();
        void launch_selected_app();
        bool launch_app_by_uid(std::uint32_t uid);
        bool launch_app_by_query(const std::string &query);

        void on_system_reset(eka2l1::system *the_sys);
        void register_draw_callback();
        void render_frame(eka2l1::epoc::screen *scr);
        void draw_menu_frame_if_idle();

        void graphics_thread_main();
        void os_thread_main();

        void poll_events();
        void handle_key_event(const SDL_KeyboardEvent &ev, bool pressed);
        void handle_controller_button(SDL_GameControllerButton button, bool pressed);
        void handle_controller_axis(SDL_GameControllerAxis axis, Sint16 value);
        void open_first_controller();

        void send_symbian_key(int scan_code, bool pressed);
        void update_overlay_locked();
        int map_sdl_key_to_symbian(SDL_Keycode key) const;
        int map_controller_button_to_symbian(SDL_GameControllerButton button) const;
    };
}
