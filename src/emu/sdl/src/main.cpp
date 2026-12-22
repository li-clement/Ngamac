/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "sdl_frontend.h"

#include <SDL.h>

#include <cstdlib>
#include <cstring>
#include <iostream>

int main(int argc, char **argv) {
    eka2l1::sdl_frontend::launch_options opts;

    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--data-dir") == 0 && i + 1 < argc) {
            opts.data_dir = argv[++i];
        } else if (std::strcmp(argv[i], "--rom") == 0 && i + 1 < argc) {
            opts.rom_path = argv[++i];
        } else if (std::strcmp(argv[i], "--mmc") == 0 && i + 1 < argc) {
            opts.mmc_path = argv[++i];
        } else if (std::strcmp(argv[i], "--app") == 0 && i + 1 < argc) {
            opts.auto_launch_app = argv[++i];
        } else if (std::strcmp(argv[i], "--cpu") == 0 && i + 1 < argc) {
            opts.cpu_backend = argv[++i];
        } else if (std::strcmp(argv[i], "--backend") == 0 && i + 1 < argc) {
            opts.graphics_backend = argv[++i];
        } else if (std::strcmp(argv[i], "--fullscreen") == 0) {
            opts.fullscreen = true;
        } else if (std::strcmp(argv[i], "--test-seconds") == 0 && i + 1 < argc) {
            opts.test_seconds = std::atoi(argv[++i]);
        } else if (std::strcmp(argv[i], "--help") == 0 || std::strcmp(argv[i], "-h") == 0) {
            std::cout
                << "EKA2L1 / N-Gage SDL2 Frontend (PC Prototype & PS5 Target)\n"
                << "Options:\n"
                << "  --data-dir <dir>       Emulator storage directory\n"
                << "  --rom <SYM.ROM>        Auto-install Symbian/N-Gage ROM if no device installed\n"
                << "  --mmc <folder>         Mount N-Gage MMC game card folder as drive E:\n"
                << "  --app <name|hex_uid>   Auto-launch app after boot\n"
                << "  --cpu <backend>        CPU backend (dynarmic or dyncom)\n"
                << "  --backend <api>        Graphics backend (metal or opengl)\n"
                << "  --fullscreen           Start in fullscreen mode\n"
                << "  --test-seconds <sec>   Auto-exit after N seconds (smoke test)\n";
            return 0;
        }
    }

    eka2l1::sdl_frontend::app frontend(std::move(opts));
    return frontend.run();
}
