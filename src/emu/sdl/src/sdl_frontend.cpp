/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "sdl_frontend.h"

#include <common/algorithm.h>
#include <common/cvt.h>
#include <common/fileutils.h>
#include <common/log.h>
#include <common/path.h>
#include <common/platform.h>
#include <common/resource.h>
#include <common/thread.h>
#include <common/version.h>
#include <cpu/arm_factory.h>
#include <drivers/itc.h>
#include <drivers/input/common.h>
#include <kernel/kernel.h>
#include <package/manager.h>
#include <services/applist/applist.h>
#include <services/init.h>
#include <services/window/screen.h>
#include <services/window/window.h>
#include <system/devices.h>
#include <system/installation/rpkg.h>
#include <utils/apacmd.h>
#include <vfs/vfs.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <unordered_set>

namespace fs = std::filesystem;

namespace eka2l1::sdl_frontend {
    namespace {
        static constexpr std::uint32_t WARE_APP_UID_START = 0x10300000;

        static bool is_system_app(const apa_app_registry &reg) {
            return (reg.land_drive == drive_z) && (reg.mandatory_info.uid < WARE_APP_UID_START);
        }

        static std::string to_lower_ascii(std::string s) {
            for (char &c : s) {
                c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
            }
            return s;
        }

        static bool directory_looks_like_mmc(const fs::path &dir) {
            std::error_code ec;
            if (!fs::is_directory(dir, ec)) {
                return false;
            }
            return fs::is_directory(dir / "System" / "Apps", ec)
                || fs::is_directory(dir / "system" / "apps", ec)
                || fs::is_directory(dir / "SYSTEM" / "APPS", ec);
        }

        static std::string find_first_mmc_in(const fs::path &root) {
            std::error_code ec;
            if (!fs::is_directory(root, ec)) {
                return {};
            }
            if (directory_looks_like_mmc(root)) {
                return root.string();
            }
            for (const auto &entry : fs::directory_iterator(root, ec)) {
                if (entry.is_directory(ec) && directory_looks_like_mmc(entry.path())) {
                    return entry.path().string();
                }
            }
            return {};
        }

        static void find_firmware_files_in_dir(const fs::path &dir, std::string &rom_out, std::string &rpkg_out) {
            std::error_code ec;
            if (!fs::is_directory(dir, ec)) {
                return;
            }
            // 优先匹配 SYM.ROM / SYS.ROM
            for (const char *preferred : { "SYM.ROM", "SYS.ROM", "sym.rom", "sys.rom" }) {
                const fs::path cand = dir / preferred;
                if (rom_out.empty() && fs::is_regular_file(cand, ec)) {
                    rom_out = cand.string();
                }
            }
            for (const auto &entry : fs::directory_iterator(dir, ec)) {
                if (!entry.is_regular_file(ec)) {
                    continue;
                }
                const std::string ext = to_lower_ascii(entry.path().extension().string());
                if (rom_out.empty() && (ext == ".rom" || ext == ".sys")) {
                    rom_out = entry.path().string();
                } else if (rpkg_out.empty() && ext == ".rpkg") {
                    rpkg_out = entry.path().string();
                }
            }
            // 若当前目录未找到，向下再查一层子目录
            if (rom_out.empty()) {
                for (const auto &entry : fs::directory_iterator(dir, ec)) {
                    if (entry.is_directory(ec)) {
                        find_firmware_files_in_dir(entry.path(), rom_out, rpkg_out);
                        if (!rom_out.empty()) {
                            break;
                        }
                    }
                }
            }
        }
    }

    app::app(launch_options opts)
        : opts_(std::move(opts)) {
    }

    app::~app() {
        shutdown_emulator();
        shutdown_sdl();
    }

    void app::auto_discover_paths() {
        std::error_code ec;
        const fs::path cwd = fs::current_path(ec);

        // 获取可执行文件/资源根目录，兼容从 Finder (.app) 或任意工作目录启动
        fs::path exe_dir;
        if (char *base_path = SDL_GetBasePath()) {
            exe_dir = fs::path(base_path).lexically_normal();
            if (exe_dir.filename().empty()) {
                exe_dir = exe_dir.parent_path();
            }
            SDL_free(base_path);
        }

        // 如果从 macOS .app 包内启动（.../Ngamac.app/Contents/Resources），定位到 .app 所在父目录
        fs::path bundle_parent_dir;
        const bool in_macos_app_bundle = (exe_dir.filename() == "Resources" && exe_dir.parent_path().filename() == "Contents");
        if (in_macos_app_bundle) {
            bundle_parent_dir = exe_dir.parent_path().parent_path().parent_path();
        }

        if (opts_.data_dir.empty()) {
#if EKA2L1_PLATFORM(PS5)
            if (fs::exists("/mnt/usb0/ngage", ec)) {
                opts_.data_dir = "/mnt/usb0/ngage";
            } else {
                opts_.data_dir = "/data/ngage";
            }
#else
            std::vector<fs::path> data_candidates;
            if (cwd != "/") {
                data_candidates.push_back(cwd / "ngage_data");
            }
            if (!bundle_parent_dir.empty()) {
                data_candidates.push_back(bundle_parent_dir / "ngage_data");
                data_candidates.push_back(bundle_parent_dir.parent_path() / "ngage_data");
                data_candidates.push_back(bundle_parent_dir.parent_path().parent_path() / "ngage_data");
            } else if (!exe_dir.empty()) {
                data_candidates.push_back(exe_dir / "ngage_data");
                data_candidates.push_back(exe_dir.parent_path() / "ngage_data");
                data_candidates.push_back(exe_dir.parent_path().parent_path() / "ngage_data");
            }
            for (const auto &cand : data_candidates) {
                if (!cand.empty() && fs::is_directory(cand, ec)) {
                    opts_.data_dir = cand.string();
                    break;
                }
            }
            if (opts_.data_dir.empty()) {
                const char *home_env = SDL_getenv("HOME");
                const bool launched_from_root_or_home = (cwd == "/") || (home_env && cwd == fs::path(home_env));
                if (in_macos_app_bundle || launched_from_root_or_home) {
                    if (char *pref_path = SDL_GetPrefPath("EKA2L1", "Ngamac")) {
                        opts_.data_dir = (fs::path(pref_path) / "ngage_data").lexically_normal().string();
                        SDL_free(pref_path);
                    }
                }
                if (opts_.data_dir.empty()) {
                    const fs::path base_for_data = (!exe_dir.empty() && launched_from_root_or_home) ? exe_dir : cwd;
                    opts_.data_dir = (base_for_data / "ngage_data").string();
                }
            }
#endif
        }

        fs::create_directories(opts_.data_dir, ec);
        load_saved_paths();

        // 若当前工作目录不可写（如 Finder 双击 .app 时 cwd 为 /），切换到可写的 data_dir，避免日志与 config.yml 写入失败
        if (cwd == "/" || in_macos_app_bundle) {
            fs::current_path(opts_.data_dir, ec);
        }

        // 候选目录：同时覆盖数据目录、当前工作目录及可执行文件/.app 所在目录及其上级（如仓库根目录下的 RH-029 v.04.10 N-GAGE QD）
        std::vector<fs::path> search_roots = {
            fs::path(opts_.data_dir),
            fs::path(opts_.data_dir) / "rom",
            fs::path(opts_.data_dir) / "games",
            cwd / "RH-029 v.04.10 N-GAGE QD",
            cwd.parent_path() / "RH-029 v.04.10 N-GAGE QD",
            cwd.parent_path().parent_path() / "RH-029 v.04.10 N-GAGE QD",
        };
        if (!bundle_parent_dir.empty()) {
            search_roots.push_back(bundle_parent_dir / "RH-029 v.04.10 N-GAGE QD");
            search_roots.push_back(bundle_parent_dir.parent_path() / "RH-029 v.04.10 N-GAGE QD");
            search_roots.push_back(bundle_parent_dir.parent_path().parent_path() / "RH-029 v.04.10 N-GAGE QD");
        }
        if (!exe_dir.empty()) {
            search_roots.push_back(exe_dir / "RH-029 v.04.10 N-GAGE QD");
            search_roots.push_back(exe_dir.parent_path() / "RH-029 v.04.10 N-GAGE QD");
            search_roots.push_back(exe_dir.parent_path().parent_path() / "RH-029 v.04.10 N-GAGE QD");
            search_roots.push_back(exe_dir.parent_path().parent_path().parent_path() / "RH-029 v.04.10 N-GAGE QD");
        }

        if (opts_.rom_path.empty()) {
            for (const auto &root : search_roots) {
                for (const char *rom_name : { "SYM.ROM", "SYS.ROM" }) {
                    const fs::path candidate = root / rom_name;
                    if (fs::is_regular_file(candidate, ec)) {
                        opts_.rom_path = candidate.string();
                        break;
                    }
                }
                if (!opts_.rom_path.empty()) {
                    break;
                }
            }
        }

        if (opts_.mmc_path.empty()) {
            for (const auto &root : search_roots) {
                std::string found = find_first_mmc_in(root);
                if (!found.empty()) {
                    opts_.mmc_path = std::move(found);
                    break;
                }
            }
        }
    }

    bool app::init_sdl() {
        SDL_SetHint(SDL_HINT_JOYSTICK_ALLOW_BACKGROUND_EVENTS, "1");

        if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_AUDIO | SDL_INIT_GAMECONTROLLER | SDL_INIT_JOYSTICK) != 0) {
            LOG_CRITICAL(FRONTEND_CMDLINE, "SDL_Init failed: {}", SDL_GetError());
            return false;
        }
        sdl_initialized_ = true;

        // 若当前工作目录下不存在 resources/，则回退到可执行文件所在目录（如从仓库根目录或 Finder 启动）
        if (!common::exists(eka2l1::host_path{ "resources/sprite_norm.vert" })) {
            char *base_path = SDL_GetBasePath();
            if (base_path) {
                const eka2l1::host_path base_root{ base_path };
                SDL_free(base_path);
                if (common::exists(eka2l1::add_path(base_root, eka2l1::host_path{ "resources/sprite_norm.vert" }))) {
                    eka2l1::set_runtime_resource_root(base_root);
                }
            }
        }

        const eka2l1::host_path controller_db = eka2l1::runtime_resource_path(eka2l1::host_path{ "resources/gamecontrollerdb.txt" });
        if (common::exists(controller_db)) {
            SDL_GameControllerAddMappingsFromFile(controller_db.c_str());
        }

#ifdef EKA2L1_HAS_METAL
        const std::string backend_lower = to_lower_ascii(opts_.graphics_backend);
        use_metal_ = backend_lower.empty() || backend_lower == "metal";
#else
        use_metal_ = false;
#endif

        if (!use_metal_) {
            SDL_GL_SetAttribute(SDL_GL_DOUBLEBUFFER, 1);
            SDL_GL_SetAttribute(SDL_GL_RED_SIZE, 8);
            SDL_GL_SetAttribute(SDL_GL_GREEN_SIZE, 8);
            SDL_GL_SetAttribute(SDL_GL_BLUE_SIZE, 8);
            SDL_GL_SetAttribute(SDL_GL_ALPHA_SIZE, 8);
            SDL_GL_SetAttribute(SDL_GL_DEPTH_SIZE, 24);
            SDL_GL_SetAttribute(SDL_GL_STENCIL_SIZE, 8);

#if EKA2L1_PLATFORM(PS5)
            opts_.fullscreen = true;
            opts_.window_width = 1920;
            opts_.window_height = 1080;
            SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
            SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
            SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
#endif
        }

        Uint32 flags = SDL_WINDOW_SHOWN | SDL_WINDOW_ALLOW_HIGHDPI;
#ifdef EKA2L1_HAS_METAL
        flags |= use_metal_ ? SDL_WINDOW_METAL : SDL_WINDOW_OPENGL;
#else
        flags |= SDL_WINDOW_OPENGL;
#endif
        if (opts_.fullscreen) {
            flags |= SDL_WINDOW_FULLSCREEN_DESKTOP;
        } else {
            flags |= SDL_WINDOW_RESIZABLE;
        }

        window_ = SDL_CreateWindow(use_metal_ ? "EKA2L1 / N-Gage (SDL2 / Metal)" : "EKA2L1 / N-Gage (SDL2)",
            SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED,
            opts_.window_width, opts_.window_height, flags);
        if (!window_) {
            LOG_CRITICAL(FRONTEND_CMDLINE, "SDL_CreateWindow failed: {}", SDL_GetError());
            return false;
        }

        SDL_ShowWindow(window_);
        SDL_RaiseWindow(window_);

        int dw = 0;
        int dh = 0;
#ifdef EKA2L1_HAS_METAL
        if (use_metal_) {
            metal_view_ = SDL_Metal_CreateView(window_);
            if (!metal_view_) {
                LOG_CRITICAL(FRONTEND_CMDLINE, "SDL_Metal_CreateView failed: {}", SDL_GetError());
                return false;
            }
            SDL_Metal_GetDrawableSize(window_, &dw, &dh);
        } else
#endif
        {
            // Create the OpenGL / GLES context on the main thread (safest on Windows WGL & PS5),
            // then release it so the graphics driver thread can adopt and make it current.
#if EKA2L1_PLATFORM(PS5) || defined(EKA2L1_SDL_USE_GLES)
            SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
            SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
            SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
            gl_context_ = SDL_GL_CreateContext(window_);
#endif
            if (!gl_context_) {
                static constexpr int gl_versions[][2] = { { 4, 6 }, { 4, 5 }, { 4, 3 }, { 3, 3 }, { 3, 2 }, { 3, 0 } };
                for (const auto &v : gl_versions) {
                    SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_CORE);
                    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, v[0]);
                    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, v[1]);
                    gl_context_ = SDL_GL_CreateContext(window_);
                    if (gl_context_) {
                        LOG_INFO(FRONTEND_CMDLINE, "Main thread created SDL OpenGL {}.{} Core context", v[0], v[1]);
                        break;
                    }
                }
            }
            if (gl_context_) {
                SDL_GL_MakeCurrent(window_, nullptr);
            }
            SDL_GL_GetDrawableSize(window_, &dw, &dh);
        }

        if (dw > 0 && dh > 0) {
            fb_width_.store(dw);
            fb_height_.store(dh);
        }

        install_macos_file_menu([this](menu_action act) {
            pending_menu_action_.store(act);
        });

        open_first_controller();
        return true;
    }

    void app::shutdown_sdl() {
        uninstall_macos_file_menu();
        if (controller_) {
            SDL_GameControllerClose(controller_);
            controller_ = nullptr;
        }
#ifdef EKA2L1_HAS_METAL
        if (metal_view_) {
            SDL_Metal_DestroyView(metal_view_);
            metal_view_ = nullptr;
        }
#endif
        if (gl_context_) {
            SDL_GL_DeleteContext(gl_context_);
            gl_context_ = nullptr;
        }
        if (window_) {
            SDL_DestroyWindow(window_);
            window_ = nullptr;
        }
        if (sdl_initialized_) {
            sdl_initialized_ = false;
            SDL_Quit();
        }
    }

    void app::open_first_controller() {
        if (controller_) {
            return;
        }
        const int num_joysticks = SDL_NumJoysticks();
        for (int i = 0; i < num_joysticks; ++i) {
            if (SDL_IsGameController(i)) {
                controller_ = SDL_GameControllerOpen(i);
                if (controller_) {
                    LOG_INFO(FRONTEND_CMDLINE, "Opened GameController: {}", SDL_GameControllerName(controller_));
                    break;
                }
            }
        }
    }

    bool app::install_rom_from_file(const std::string &rom_path, const std::string &rpkg_path) {
        if (!symsys_ || rom_path.empty()) {
            return false;
        }
        device_manager *dvcmngr = symsys_->get_device_manager();
        if (!dvcmngr) {
            return false;
        }

        const std::size_t before_total = dvcmngr->total();
        LOG_INFO(FRONTEND_CMDLINE, "Installing ROM from: {} (rpkg={})", rom_path, rpkg_path.empty() ? "none" : rpkg_path);
        const host_path rom_resident_path(eka2l1::add_path(conf_.storage, "roms/"));
        const host_path root_z_path(eka2l1::add_path(conf_.storage, "drives/z/"));
        common::create_directories(rom_resident_path);
        common::create_directories(root_z_path);

        const device_installation_error err = loader::install_rom_with_optional_rpkg(
            dvcmngr,
            host_path{ rom_path },
            rpkg_path.empty() ? host_path{} : host_path{ rpkg_path },
            rom_resident_path,
            root_z_path,
            false,
            nullptr,
            nullptr);

        if (err != device_installation_none && err != device_installation_already_exist) {
            LOG_ERROR(FRONTEND_CMDLINE, "Failed to install ROM {} (error={})", rom_path, static_cast<int>(err));
            std::lock_guard<std::mutex> guard(ui_mutex_);
            status_message_ = "ROM INSTALL FAILED (ERR " + std::to_string(static_cast<int>(err)) + ")";
            update_overlay_locked();
            return false;
        }

        opts_.rom_path = rom_path;
        dvcmngr->save_devices();
        if (dvcmngr->total() > before_total && dvcmngr->total() > 0) {
            conf_.device = static_cast<int>(dvcmngr->total() - 1);
        }
        LOG_INFO(FRONTEND_CMDLINE, "Device ROM ready ({} devices total)", dvcmngr->total());
        return dvcmngr->total() > 0;
    }

    void app::load_saved_paths() {
        if (opts_.data_dir.empty()) {
            return;
        }
        std::error_code ec;
        const fs::path cfg_path = fs::path(opts_.data_dir) / "sdl_paths.cfg";
        std::ifstream in(cfg_path);
        if (!in.is_open()) {
            return;
        }
        std::string line;
        while (std::getline(in, line)) {
            while (!line.empty() && (line.back() == '\r' || line.back() == '\n')) {
                line.pop_back();
            }
            if (line.rfind("rom=", 0) == 0 && opts_.rom_path.empty()) {
                const std::string val = line.substr(4);
                if (!val.empty() && fs::exists(val, ec)) {
                    opts_.rom_path = val;
                }
            } else if (line.rfind("games=", 0) == 0 && opts_.mmc_path.empty()) {
                const std::string val = line.substr(6);
                if (!val.empty() && fs::is_directory(val, ec)) {
                    opts_.mmc_path = val;
                }
            }
        }
    }

    void app::save_paths() const {
        if (opts_.data_dir.empty()) {
            return;
        }
        const fs::path cfg_path = fs::path(opts_.data_dir) / "sdl_paths.cfg";
        std::ofstream out(cfg_path, std::ios::trunc);
        if (!out.is_open()) {
            return;
        }
        if (!opts_.rom_path.empty()) {
            out << "rom=" << opts_.rom_path << "\n";
        }
        if (!opts_.mmc_path.empty()) {
            out << "games=" << opts_.mmc_path << "\n";
        }
    }

    bool app::install_firmware_from_path(const std::string &path) {
        if (path.empty() || !symsys_) {
            return false;
        }
        std::error_code ec;
        std::string rom_file;
        std::string rpkg_file;

        const fs::path p(path);
        if (fs::is_directory(p, ec)) {
            find_firmware_files_in_dir(p, rom_file, rpkg_file);
        } else if (fs::is_regular_file(p, ec)) {
            const std::string ext = to_lower_ascii(p.extension().string());
            if (ext == ".rpkg") {
                rpkg_file = path;
                std::string dummy_rpkg;
                find_firmware_files_in_dir(p.parent_path(), rom_file, dummy_rpkg);
                if (rom_file.empty()) {
                    rom_file = opts_.rom_path;
                }
            } else {
                rom_file = path;
                // 自动检测同目录下的 .rpkg（如有）
                std::string dummy_rom;
                find_firmware_files_in_dir(p.parent_path(), dummy_rom, rpkg_file);
            }
        }

        if (rom_file.empty()) {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            status_message_ = "NO ROM/SYS FILE FOUND IN SELECTED PATH";
            update_overlay_locked();
            return false;
        }

        if (!install_rom_from_file(rom_file, rpkg_file)) {
            return false;
        }

        save_paths();
        if (!device_booted_) {
            boot_device_if_ready();
        }
        {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            status_message_ = "FIRMWARE READY: " + fs::path(rom_file).filename().string();
        }
        refresh_app_list();
        return true;
    }

    bool app::install_rom_if_needed() {
        device_manager *dvcmngr = symsys_->get_device_manager();
        if (!dvcmngr) {
            return false;
        }
        if (dvcmngr->total() > 0) {
            return true;
        }
        if (opts_.rom_path.empty()) {
            LOG_WARN(FRONTEND_CMDLINE, "No Symbian/N-Gage device installed and no firmware found.");
            status_message_ = "SELECT FIRMWARE (CMD+O / F3) AND GAMES FOLDER (F4)";
            return false;
        }
        return install_firmware_from_path(opts_.rom_path);
    }

    void app::boot_device_if_ready() {
        if (!symsys_ || device_booted_) {
            return;
        }
        device_manager *dvcmngr = symsys_->get_device_manager();
        if (!dvcmngr || dvcmngr->total() == 0) {
            return;
        }

        symsys_->startup();
        if (!symsys_->set_device(conf_.device)) {
            conf_.device = 0;
            symsys_->rescan_devices(drive_z);
            symsys_->set_device(0);
        }

        if (device *dvc = dvcmngr->get_current()) {
            device_label_ = dvc->model + " (" + dvc->firmware_code + ")";
            LOG_INFO(FRONTEND_CMDLINE, "Active device: {}", device_label_);
        }

        symsys_->mount_device_drives();
        symsys_->mount(drive_z, drive_media::rom,
            eka2l1::add_path(conf_.storage, "/drives/z/"), io_attrib_internal | io_attrib_write_protected);

        mount_mmc_if_available();
        symsys_->initialize_user_parties();

        if (manager::packages *pkgmngr = symsys_->get_packages()) {
            pkgmngr->load_registries();
            pkgmngr->migrate_legacy_registries();
        }

        on_system_reset(symsys_.get());
        refresh_app_list();

        os_thread_ = std::thread(&app::os_thread_main, this);
        device_booted_ = true;
    }

    void app::handle_pending_menu_action() {
        const menu_action act = pending_menu_action_.exchange(menu_action::none);
        if (act == menu_action::none) {
            return;
        }

        if (act == menu_action::open_firmware) {
            const std::string chosen = show_open_firmware_dialog();
            if (!chosen.empty()) {
                install_firmware_from_path(chosen);
            }
        } else if (act == menu_action::open_games_folder) {
            const std::string chosen = show_open_games_folder_dialog();
            if (!chosen.empty()) {
                opts_.mmc_path = chosen;
                save_paths();
                mount_mmc_if_available();
                refresh_app_list();
                std::lock_guard<std::mutex> guard(ui_mutex_);
                if (!device_booted_) {
                    status_message_ = "FOUND " + std::to_string(apps_.size()) + " GAMES - SELECT FIRMWARE (CMD+O / F3) TO PLAY";
                } else {
                    status_message_ = "FOUND " + std::to_string(apps_.size()) + " GAMES IN " + mmc_label_;
                }
                update_overlay_locked();
            }
        }
    }

    void app::mount_mmc_path(const std::string &mmc_dir) {
        if (mmc_dir.empty() || !symsys_) {
            return;
        }
        io_system *io = symsys_->get_io_system();
        if (!io) {
            return;
        }
        io->unmount(drive_e);
        io->mount_physical_path(drive_e, drive_media::physical,
            io_attrib_removeable, host_path{ mmc_dir });
        LOG_INFO(FRONTEND_CMDLINE, "Mounted MMC game card on drive E: {}", mmc_dir);
    }

    void app::mount_mmc_if_available() {
        if (opts_.mmc_path.empty()) {
            mmc_label_ = "NONE";
            return;
        }

        mmc_label_ = fs::path(opts_.mmc_path).filename().string();
        if (mmc_label_.empty()) {
            mmc_label_ = opts_.mmc_path;
        }

        if (!symsys_) {
            return;
        }

        const fs::path games_root(opts_.mmc_path);
        if (directory_looks_like_mmc(games_root)) {
            mount_mmc_path(opts_.mmc_path);
        } else {
            const std::string first_mmc = find_first_mmc_in(games_root);
            if (!first_mmc.empty()) {
                mount_mmc_path(first_mmc);
            }
        }
    }

    void app::refresh_app_list() {
        std::error_code ec;
        const bool has_games_dir = !opts_.mmc_path.empty() && fs::is_directory(opts_.mmc_path, ec);
        const bool single_mmc_dir = has_games_dir && directory_looks_like_mmc(opts_.mmc_path);

        // 若用户选择了单个游戏卡目录且固件已就绪，挂载并重新扫描注册表
        if (single_mmc_dir && symsys_ && alserv_) {
            mount_mmc_path(opts_.mmc_path);
            alserv_->rescan_registries(symsys_->get_io_system());
        }

        std::lock_guard<std::mutex> guard(ui_mutex_);
        apps_.clear();

        if (has_games_dir && !single_mmc_dir) {
            // 多游戏目录模式：直接扫描目录内的每个游戏子目录和 .sis/.sisx 文件
            for (const auto &item : fs::directory_iterator(opts_.mmc_path, ec)) {
                if (item.is_directory(ec)) {
                    const std::string found_mmc = find_first_mmc_in(item.path());
                    if (!found_mmc.empty()) {
                        app_list_entry entry;
                        entry.name = item.path().filename().string();
                        entry.mmc_dir = found_mmc;
                        apps_.push_back(std::move(entry));
                    }
                } else if (item.is_regular_file(ec)) {
                    const std::string ext = to_lower_ascii(item.path().extension().string());
                    if (ext == ".sis" || ext == ".sisx") {
                        app_list_entry entry;
                        entry.name = item.path().stem().string();
                        entry.sis_path = item.path().string();
                        apps_.push_back(std::move(entry));
                    }
                }
            }
        }

        // 合并已安装的应用（单卡模式列出 E:/C: 全部游戏；多游戏目录模式补充 C: 上已装游戏及可选系统应用）
        if (alserv_) {
            auto &regs = alserv_->get_registerations();
            for (auto &reg : regs) {
                if (reg.caps.is_hidden) {
                    continue;
                }
                const bool sys_app = is_system_app(reg);
                if (!show_system_apps_ && sys_app) {
                    continue;
                }
                // 多游戏目录模式下，跳过当前恰好挂载在 E: 盘的重复项（已由文件夹列表展示）
                if (has_games_dir && !single_mmc_dir && reg.land_drive == drive_e) {
                    continue;
                }
                app_list_entry entry;
                entry.uid = reg.mandatory_info.uid;
                entry.name = common::ucs2_to_utf8(reg.mandatory_info.long_caption.to_std_string(nullptr));
                if (entry.name.empty()) {
                    entry.name = common::ucs2_to_utf8(reg.mandatory_info.short_caption.to_std_string(nullptr));
                }
                if (entry.name.empty()) {
                    entry.name = "UNNAMED APP";
                }
                entry.is_system = sys_app;
                apps_.push_back(std::move(entry));
            }
        } else if (single_mmc_dir) {
            // 固件尚未选择时，也先展示当前游戏卡目录名
            app_list_entry entry;
            entry.name = fs::path(opts_.mmc_path).filename().string();
            entry.mmc_dir = opts_.mmc_path;
            apps_.push_back(std::move(entry));
        }

        std::sort(apps_.begin(), apps_.end(), [](const app_list_entry &a, const app_list_entry &b) {
            if (a.is_system != b.is_system) {
                return !a.is_system;
            }
            return to_lower_ascii(a.name) < to_lower_ascii(b.name);
        });

        LOG_INFO(FRONTEND_CMDLINE, "Listed {} games/apps", apps_.size());
        if (selected_app_ >= static_cast<int>(apps_.size())) {
            selected_app_ = apps_.empty() ? 0 : static_cast<int>(apps_.size()) - 1;
        }
        update_overlay_locked();
    }

    bool app::launch_app_by_uid(std::uint32_t uid) {
        if (!symsys_ || !alserv_) {
            return false;
        }

        apa_app_registry *reg = alserv_->get_registration(uid);
        if (!reg) {
            LOG_ERROR(FRONTEND_CMDLINE, "App UID 0x{:08X} not found in applist", uid);
            return false;
        }

        const std::string name = common::ucs2_to_utf8(reg->mandatory_info.long_caption.to_std_string(nullptr));
        LOG_INFO(FRONTEND_CMDLINE, "Launching Symbian/N-Gage app: {} (0x{:08X})", name, uid);

        epoc::apa::command_line cmdline;
        kernel_system *kern = symsys_->get_kernel_system();
        kern->lock();
        const bool ok = alserv_->launch_app(*reg, cmdline, nullptr, [this](kernel::process * /*pr*/) {
            LOG_INFO(FRONTEND_CMDLINE, "Symbian app exited, returning to launcher menu");
            app_running_.store(false);
            std::lock_guard<std::mutex> guard(ui_mutex_);
            mode_ = ui_mode::menu;
            status_message_ = "APP EXITED";
            update_overlay_locked();
        });
        kern->unlock();

        if (ok) {
            app_running_.store(true);
            std::lock_guard<std::mutex> guard(ui_mutex_);
            mode_ = ui_mode::game;
            status_message_ = "RUNNING: " + name;
            update_overlay_locked();
        }
        return ok;
    }

    bool app::launch_app_by_query(const std::string &query) {
        if (query.empty()) {
            return false;
        }

        // Try hex UID first (e.g. 0x101F8C19 or 101F8C19)
        try {
            std::size_t idx = 0;
            const unsigned long uid = std::stoul(query, &idx, 16);
            if (idx == query.size()) {
                return launch_app_by_uid(static_cast<std::uint32_t>(uid));
            }
        } catch (...) {
        }

        const std::string needle = to_lower_ascii(query);
        int matched_index = -1;
        {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            for (int i = 0; i < static_cast<int>(apps_.size()); ++i) {
                if (to_lower_ascii(apps_[static_cast<std::size_t>(i)].name).find(needle) != std::string::npos) {
                    matched_index = i;
                    break;
                }
            }
        }
        if (matched_index >= 0) {
            {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                selected_app_ = matched_index;
            }
            launch_selected_app();
            return app_running_.load();
        }
        return false;
    }

    void app::launch_selected_app() {
        app_list_entry chosen;
        {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            if (apps_.empty() || selected_app_ < 0 || selected_app_ >= static_cast<int>(apps_.size())) {
                return;
            }
            chosen = apps_[static_cast<std::size_t>(selected_app_)];
        }

        if (!device_booted_ || !symsys_ || !alserv_) {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            status_message_ = "SELECT FIRMWARE FIRST (CMD+O / F3)";
            update_overlay_locked();
            return;
        }

        if (chosen.uid != 0) {
            launch_app_by_uid(chosen.uid);
            return;
        }

        if (!chosen.mmc_dir.empty()) {
            mount_mmc_path(chosen.mmc_dir);
            alserv_->rescan_registries(symsys_->get_io_system());

            std::uint32_t found_uid = 0;
            auto &regs = alserv_->get_registerations();
            for (auto &reg : regs) {
                if (!reg.caps.is_hidden && reg.land_drive == drive_e) {
                    found_uid = reg.mandatory_info.uid;
                    break;
                }
            }
            if (found_uid != 0) {
                launch_app_by_uid(found_uid);
            } else {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                status_message_ = "NO LAUNCHABLE APP IN " + chosen.name;
                update_overlay_locked();
            }
            return;
        }

        if (!chosen.sis_path.empty()) {
            manager::packages *pkgmngr = symsys_->get_packages();
            if (!pkgmngr) {
                return;
            }
            std::unordered_set<std::uint32_t> before_uids;
            for (auto &reg : alserv_->get_registerations()) {
                before_uids.insert(reg.mandatory_info.uid);
            }
            const auto res = pkgmngr->install_package(host_path{ chosen.sis_path }, drive_c, nullptr, nullptr, true, false);
            if (res == package::installation_result_success) {
                alserv_->rescan_registries(symsys_->get_io_system());
                std::uint32_t new_uid = 0;
                for (auto &reg : alserv_->get_registerations()) {
                    if (!reg.caps.is_hidden && before_uids.find(reg.mandatory_info.uid) == before_uids.end()) {
                        new_uid = reg.mandatory_info.uid;
                        break;
                    }
                }
                refresh_app_list();
                if (new_uid != 0) {
                    launch_app_by_uid(new_uid);
                }
            } else {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                status_message_ = "SIS INSTALL FAILED: " + chosen.name;
                update_overlay_locked();
            }
        }
    }

    void app::on_system_reset(eka2l1::system *the_sys) {
        kernel_system *kern = the_sys->get_kernel_system();
        if (!kern) {
            return;
        }

        winserv_ = reinterpret_cast<window_server *>(kern->get_by_name<service::server>(
            eka2l1::get_winserv_name_by_epocver(the_sys->get_symbian_version_use())));
        alserv_ = reinterpret_cast<applist_server *>(kern->get_by_name<service::server>(
            eka2l1::get_app_list_server_name_by_epocver(the_sys->get_symbian_version_use())));

        register_draw_callback();
    }

    void app::register_draw_callback() {
        if (!winserv_) {
            return;
        }

        epoc::screen *scr = winserv_->get_screens();
        while (scr) {
            scr->add_screen_redraw_callback(this, [](void *userdata, epoc::screen *screen_ptr, const bool /*is_dsa*/) {
                auto *self = reinterpret_cast<app *>(userdata);
                self->render_frame(screen_ptr);
            });
            scr = scr->next;
        }
    }

    void app::render_frame(epoc::screen *scr) {
        if (!graphics_driver_ || quit_.load()) {
            return;
        }

        graphics_driver_->wait_for(&present_status_);

        const int w = std::max(1, fb_width_.load());
        const int h = std::max(1, fb_height_.load());
        const eka2l1::vec2 swapchain_size(w, h);

        drivers::graphics_command_builder builder;
        builder.set_swapchain_size(swapchain_size);
        builder.backup_state();
        builder.bind_bitmap(0);
        builder.set_feature(drivers::graphics_feature::cull, false);
        builder.set_feature(drivers::graphics_feature::depth_test, false);
        builder.set_feature(drivers::graphics_feature::blend, false);
        builder.set_feature(drivers::graphics_feature::clipping, false);
        builder.set_feature(drivers::graphics_feature::stencil_test, false);

        eka2l1::rect viewport;
        viewport.size = swapchain_size;
        builder.set_viewport(viewport);
        builder.clear({ 0.04f, 0.06f, 0.10f, 1.0f, 0.0f, 0.0f }, drivers::draw_buffer_bit_color_buffer);

        const drivers::filter_option filter = conf_.nearest_neighbor_filtering
            ? drivers::filter_option::nearest
            : drivers::filter_option::linear;

        if (scr && scr->screen_texture) {
            const auto &crr_mode = scr->current_mode();
            const eka2l1::vec2 size = crr_mode.size;
            if (size.x > 0 && size.y > 0) {
                float width = static_cast<float>(swapchain_size.x);
                float height = static_cast<float>(size.y) * width / static_cast<float>(size.x);
                if (height > static_cast<float>(swapchain_size.y)) {
                    height = static_cast<float>(swapchain_size.y);
                    width = static_cast<float>(size.x) * height / static_cast<float>(size.y);
                }

                const int x = static_cast<int>((static_cast<float>(swapchain_size.x) - width) * 0.5f);
                const int y = static_cast<int>((static_cast<float>(swapchain_size.y) - height) * 0.5f);

                scr->set_native_scale_factor(graphics_driver_.get(), width / static_cast<float>(size.x),
                    height / static_cast<float>(size.y));
                scr->absolute_pos = eka2l1::vec2(x, y);

                eka2l1::rect src;
                src.size = size * scr->display_scale_factor;

                eka2l1::rect dest;
                dest.top = eka2l1::vec2(x, y);
                dest.size = eka2l1::vec2(static_cast<int>(width), static_cast<int>(height));
                drivers::advance_draw_pos_around_origin(dest, scr->ui_rotation);
                if (scr->ui_rotation % 180 != 0) {
                    std::swap(dest.size.x, dest.size.y);
                    std::swap(src.size.x, src.size.y);
                }

                builder.set_texture_filter(scr->screen_texture, true, filter);
                builder.set_texture_filter(scr->screen_texture, false, filter);
                builder.draw_bitmap(scr->screen_texture, 0, dest, src, eka2l1::vec2(0, 0),
                    static_cast<float>(scr->ui_rotation), 0);
                game_frames_.fetch_add(1, std::memory_order_relaxed);
            }
        }

        // Composite menu / virtual numpad overlay if active
        {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            if (mode_ != ui_mode::game) {
                if (overlay_tex_ == 0) {
                    overlay_tex_ = drivers::create_texture(graphics_driver_.get(), 2, 0,
                        drivers::texture_format::rgba, drivers::texture_format::rgba,
                        drivers::texture_data_type::ubyte,
                        overlay_.rgba_data(), overlay_.rgba_size(),
                        eka2l1::vec3(overlay_ui::WIDTH, overlay_ui::HEIGHT, 0));
                } else if (overlay_.dirty()) {
                    builder.update_texture(overlay_tex_,
                        reinterpret_cast<const char *>(overlay_.rgba_data()),
                        overlay_.rgba_size(), 0,
                        drivers::texture_format::rgba, drivers::texture_data_type::ubyte,
                        eka2l1::vec3(0, 0, 0),
                        eka2l1::vec3(overlay_ui::WIDTH, overlay_ui::HEIGHT, 0));
                }
                overlay_.clear_dirty();

                if (overlay_tex_ != 0) {
                    builder.set_feature(drivers::graphics_feature::blend, true);
                    builder.blend_formula(drivers::blend_equation::add, drivers::blend_equation::add,
                        drivers::blend_factor::frag_out_alpha, drivers::blend_factor::one_minus_frag_out_alpha,
                        drivers::blend_factor::one, drivers::blend_factor::one_minus_frag_out_alpha);

                    eka2l1::rect osrc;
                    osrc.size = eka2l1::vec2(overlay_ui::WIDTH, overlay_ui::HEIGHT);

                    // Fit 16:9 overlay nicely inside window
                    float ow = static_cast<float>(swapchain_size.x);
                    float oh = ow * static_cast<float>(overlay_ui::HEIGHT) / static_cast<float>(overlay_ui::WIDTH);
                    if (oh > static_cast<float>(swapchain_size.y)) {
                        oh = static_cast<float>(swapchain_size.y);
                        ow = oh * static_cast<float>(overlay_ui::WIDTH) / static_cast<float>(overlay_ui::HEIGHT);
                    }
                    eka2l1::rect odest;
                    odest.top = eka2l1::vec2(
                        static_cast<int>((static_cast<float>(swapchain_size.x) - ow) * 0.5f),
                        static_cast<int>((static_cast<float>(swapchain_size.y) - oh) * 0.5f));
                    odest.size = eka2l1::vec2(static_cast<int>(ow), static_cast<int>(oh));

                    builder.set_texture_filter(overlay_tex_, true, drivers::filter_option::nearest);
                    builder.set_texture_filter(overlay_tex_, false, drivers::filter_option::nearest);
                    builder.draw_bitmap(overlay_tex_, 0, odest, osrc, eka2l1::vec2(0, 0), 0.0f, 0);
                    builder.set_feature(drivers::graphics_feature::blend, false);
                }
            }
        }

        builder.load_backup_state();

        present_status_ = -100;
        builder.present(&present_status_);

        drivers::command_list cmd_list = builder.retrieve_command_list();
        graphics_driver_->submit_command_list(cmd_list);
        rendered_frames_.fetch_add(1, std::memory_order_relaxed);
    }

    void app::draw_menu_frame_if_idle() {
        ui_mode current_mode = ui_mode::game;
        {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            current_mode = mode_;
        }
        if (current_mode != ui_mode::game) {
            epoc::screen *scr = winserv_ ? winserv_->get_screens() : nullptr;
            render_frame(scr);
        }
    }

    void app::graphics_thread_main() {
        common::set_thread_name("SDL Graphics Thread");
        common::set_thread_priority(common::thread_priority_high);

        drivers::window_system_info wsi;
        wsi.surface_width = static_cast<std::uint32_t>(fb_width_.load());
        wsi.surface_height = static_cast<std::uint32_t>(fb_height_.load());

#ifdef EKA2L1_HAS_METAL
        if (use_metal_) {
            wsi.type = drivers::window_system_type::sdl;
            wsi.render_surface = SDL_Metal_GetLayer(metal_view_);
            graphics_driver_ = drivers::create_graphics_driver(drivers::graphic_api::metal, wsi);
            if (!graphics_driver_) {
                LOG_CRITICAL(FRONTEND_CMDLINE, "Failed to create Metal graphics driver!");
                graphics_init_done_.set();
                return;
            }
        } else
#endif
        {
            wsi.type = drivers::window_system_type::sdl;
            wsi.render_window = window_;
            wsi.display_connection = gl_context_;
            graphics_driver_ = drivers::create_graphics_driver(drivers::graphic_api::opengl, wsi);
            if (!graphics_driver_) {
                LOG_CRITICAL(FRONTEND_CMDLINE, "Failed to create OpenGL/GLES graphics driver!");
                graphics_init_done_.set();
                return;
            }
        }

        graphics_driver_->update_surface_size(eka2l1::vec2(fb_width_.load(), fb_height_.load()));
        graphics_driver_->set_display_hook([]() {});

        if (symsys_) {
            symsys_->set_graphics_driver(graphics_driver_.get());
        }

        graphics_init_done_.set();
        graphics_driver_->run();
        graphics_driver_.reset();
    }

    void app::os_thread_main() {
        common::set_thread_name("Symbian OS Thread");
        common::set_thread_priority(common::thread_priority_high);

        while (!quit_.load()) {
            try {
                symsys_->loop();
            } catch (const std::exception &exc) {
                LOG_ERROR(FRONTEND_CMDLINE, "Symbian OS loop exited with exception: {}", exc.what());
                quit_.store(true);
                break;
            }
        }
    }

    bool app::init_emulator() {
        auto_discover_paths();
        log::setup_log(nullptr);

        conf_.storage = host_path{ opts_.data_dir };
        conf_.deserialize();
        conf_.storage = host_path{ opts_.data_dir };
        if (!opts_.cpu_backend.empty()) {
            conf_.cpu_backend = opts_.cpu_backend;
        } else if (conf_.cpu_backend.empty() || conf_.cpu_backend == "dyncom") {
            conf_.cpu_backend = arm::host_can_jit() ? "dynarmic" : "dyncom";
        }
        conf_.nearest_neighbor_filtering = true;
        if (log::filterings) {
            log::filterings->parse_filter_string(conf_.log_filter);
        }

        LOG_INFO(FRONTEND_CMDLINE, "EKA2L1 SDL Frontend ({}-{}) cpu={} data_dir={}", GIT_BRANCH, GIT_COMMIT_HASH, conf_.cpu_backend, opts_.data_dir);

        app_settings_ = std::make_unique<config::app_settings>(&conf_);
        system_create_components comp;
        comp.audio_ = nullptr;
        comp.graphics_ = nullptr;
        comp.conf_ = &conf_;
        comp.settings_ = app_settings_.get();

        symsys_ = std::make_unique<eka2l1::system>(comp);

        const bool has_device = install_rom_if_needed();

        audio_driver_ = drivers::make_audio_driver(drivers::audio_driver_backend::sdl2,
            conf_.audio_master_volume, drivers::player_type_tsf);
        if (audio_driver_) {
            audio_driver_->set_bank_path(drivers::MIDI_BANK_TYPE_HSB, host_path{ conf_.hsb_bank_path });
            audio_driver_->set_bank_path(drivers::MIDI_BANK_TYPE_SF2, host_path{ conf_.sf2_bank_path });
            symsys_->set_audio_driver(audio_driver_.get());
        }

        sensor_driver_ = drivers::sensor_driver::instantiate();
        if (sensor_driver_) {
            symsys_->set_sensor_driver(sensor_driver_.get());
        }

        // Start graphics driver thread first so the OpenGL/GLES context is live before device boot.
        graphics_init_done_.reset();
        graphics_thread_ = std::thread(&app::graphics_thread_main, this);
        graphics_init_done_.wait();
        if (!graphics_driver_) {
            return false;
        }

        system_reset_cbh_ = symsys_->add_system_reset_callback([this](eka2l1::system *the_sys) {
            on_system_reset(the_sys);
        });

        if (has_device) {
            boot_device_if_ready();
            if (!opts_.auto_launch_app.empty()) {
                launch_app_by_query(opts_.auto_launch_app);
            }
        } else {
            mount_mmc_if_available();
            refresh_app_list();
        }

        return true;
    }

    void app::shutdown_emulator() {
        quit_.store(true);

        if (audio_driver_) {
            audio_driver_->suspend();
        }
        if (symsys_) {
            symsys_->request_exit();
            if (kernel_system *kern = symsys_->get_kernel_system()) {
                kern->stop_cores_idling();
            }
        }
        if (os_thread_.joinable()) {
            os_thread_.join();
        }
        // Destroy symsys while graphics_driver_ and audio_driver_ are still alive so
        // window_server::screens->deinit(drv) and DSP streams can tear down cleanly.
        symsys_.reset();
        if (graphics_driver_) {
            graphics_driver_->abort();
        }
        if (graphics_thread_.joinable()) {
            graphics_thread_.join();
        }
        sensor_driver_.reset();
        audio_driver_.reset();
    }

    void app::send_symbian_key(int scan_code, bool pressed) {
        if (!winserv_ || scan_code == 0) {
            return;
        }
        drivers::input_event evt;
        evt.type_ = drivers::input_event_type::key_raw;
        evt.time_ = 0;
        evt.key_.code_ = scan_code;
        evt.key_.state_ = pressed ? drivers::key_state::pressed : drivers::key_state::released;
        winserv_->queue_input_from_driver(evt);
    }

    void app::update_overlay_locked() {
        if (mode_ == ui_mode::menu) {
            overlay_.render_menu(device_label_, mmc_label_, apps_, selected_app_,
                show_system_apps_, app_running_.load(), status_message_);
        } else if (mode_ == ui_mode::numpad) {
            overlay_.render_numpad(numpad_cursor_);
        }
    }

    int app::map_sdl_key_to_symbian(SDL_Keycode key) const {
        switch (key) {
        case SDLK_UP: return epoc::std_key_up_arrow;
        case SDLK_DOWN: return epoc::std_key_down_arrow;
        case SDLK_LEFT: return epoc::std_key_left_arrow;
        case SDLK_RIGHT: return epoc::std_key_right_arrow;
        case SDLK_RETURN:
        case SDLK_SPACE: return epoc::std_key_device_3; // D-pad center / OK
        case SDLK_q: return epoc::std_key_device_0;     // Left Softkey
        case SDLK_e: return epoc::std_key_device_1;     // Right Softkey
        case SDLK_BACKSPACE: return epoc::std_key_backspace; // C / Clear
        case SDLK_m: return epoc::std_key_application_0; // Menu key
        case SDLK_z: return '5';                        // N-Gage Action A
        case SDLK_x: return '7';                        // N-Gage Action B
        case SDLK_0: case SDLK_KP_0: return '0';
        case SDLK_1: case SDLK_KP_1: return '1';
        case SDLK_2: case SDLK_KP_2: return '2';
        case SDLK_3: case SDLK_KP_3: return '3';
        case SDLK_4: case SDLK_KP_4: return '4';
        case SDLK_5: case SDLK_KP_5: return '5';
        case SDLK_6: case SDLK_KP_6: return '6';
        case SDLK_7: case SDLK_KP_7: return '7';
        case SDLK_8: case SDLK_KP_8: return '8';
        case SDLK_9: case SDLK_KP_9: return '9';
        case SDLK_KP_MULTIPLY:
        case SDLK_ASTERISK: return epoc::std_key_nkp_asterisk;
        case SDLK_HASH:
        case SDLK_SLASH: return epoc::std_key_hash;
        default: return 0;
        }
    }

    int app::map_controller_button_to_symbian(SDL_GameControllerButton button) const {
        // DualSense / Xbox -> N-Gage QD layout
        switch (button) {
        case SDL_CONTROLLER_BUTTON_DPAD_UP: return epoc::std_key_up_arrow;
        case SDL_CONTROLLER_BUTTON_DPAD_DOWN: return epoc::std_key_down_arrow;
        case SDL_CONTROLLER_BUTTON_DPAD_LEFT: return epoc::std_key_left_arrow;
        case SDL_CONTROLLER_BUTTON_DPAD_RIGHT: return epoc::std_key_right_arrow;
        case SDL_CONTROLLER_BUTTON_A: return '5';                     // Cross -> N-Gage primary action (5)
        case SDL_CONTROLLER_BUTTON_B: return '7';                     // Circle -> N-Gage secondary action (7)
        case SDL_CONTROLLER_BUTTON_X: return epoc::std_key_device_3;  // Square -> Center OK
        case SDL_CONTROLLER_BUTTON_Y: return epoc::std_key_backspace; // Triangle -> C / Backspace
        case SDL_CONTROLLER_BUTTON_LEFTSHOULDER: return epoc::std_key_device_0;  // L1 -> Left Softkey
        case SDL_CONTROLLER_BUTTON_RIGHTSHOULDER: return epoc::std_key_device_1; // R1 -> Right Softkey
        case SDL_CONTROLLER_BUTTON_START: return epoc::std_key_application_0;    // Options -> Menu
        case SDL_CONTROLLER_BUTTON_BACK: return '0';                             // Create/Share -> 0
        default: return 0;
        }
    }

    void app::handle_key_event(const SDL_KeyboardEvent &ev, bool pressed) {
        if (ev.repeat && mode_ == ui_mode::game) {
            return;
        }

        if (pressed) {
            if (ev.keysym.sym == SDLK_ESCAPE) {
                quit_.store(true);
                return;
            }
            if (ev.keysym.sym == SDLK_F1) {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                mode_ = (mode_ == ui_mode::menu) ? ui_mode::game : ui_mode::menu;
                update_overlay_locked();
                return;
            }
            if (ev.keysym.sym == SDLK_TAB) {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                mode_ = (mode_ == ui_mode::numpad) ? ui_mode::game : ui_mode::numpad;
                update_overlay_locked();
                return;
            }
            if (ev.keysym.sym == SDLK_F2) {
                show_system_apps_ = !show_system_apps_;
                refresh_app_list();
                return;
            }
            if (ev.keysym.sym == SDLK_F3) {
                pending_menu_action_.store(menu_action::open_firmware);
                return;
            }
            if (ev.keysym.sym == SDLK_F4) {
                pending_menu_action_.store(menu_action::open_games_folder);
                return;
            }
        }

        ui_mode current = ui_mode::game;
        {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            current = mode_;
        }

        if (current == ui_mode::menu) {
            if (!pressed) {
                return;
            }
            if (ev.keysym.sym == SDLK_UP) {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                if (!apps_.empty()) {
                    selected_app_ = (selected_app_ - 1 + static_cast<int>(apps_.size())) % static_cast<int>(apps_.size());
                    update_overlay_locked();
                }
            } else if (ev.keysym.sym == SDLK_DOWN) {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                if (!apps_.empty()) {
                    selected_app_ = (selected_app_ + 1) % static_cast<int>(apps_.size());
                    update_overlay_locked();
                }
            } else if (ev.keysym.sym == SDLK_RETURN || ev.keysym.sym == SDLK_SPACE) {
                launch_selected_app();
            }
            return;
        }

        if (current == ui_mode::numpad) {
            const auto &keys = overlay_ui::numpad_keys();
            const int total = static_cast<int>(keys.size());
            if (ev.keysym.sym == SDLK_RETURN || ev.keysym.sym == SDLK_SPACE) {
                send_symbian_key(keys[static_cast<std::size_t>(numpad_cursor_)].symbian_scan_code, pressed);
                return;
            }
            if (!pressed) {
                return;
            }
            std::lock_guard<std::mutex> guard(ui_mutex_);
            if (ev.keysym.sym == SDLK_LEFT) numpad_cursor_ = (numpad_cursor_ + total - 1) % total;
            else if (ev.keysym.sym == SDLK_RIGHT) numpad_cursor_ = (numpad_cursor_ + 1) % total;
            else if (ev.keysym.sym == SDLK_UP) numpad_cursor_ = (numpad_cursor_ + total - 4) % total;
            else if (ev.keysym.sym == SDLK_DOWN) numpad_cursor_ = (numpad_cursor_ + 4) % total;
            update_overlay_locked();
            return;
        }

        send_symbian_key(map_sdl_key_to_symbian(ev.keysym.sym), pressed);
    }

    void app::handle_controller_button(SDL_GameControllerButton button, bool pressed) {
        if (pressed && button == SDL_CONTROLLER_BUTTON_RIGHTSTICK) {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            mode_ = (mode_ == ui_mode::menu) ? ui_mode::game : ui_mode::menu;
            update_overlay_locked();
            return;
        }
        if (pressed && button == SDL_CONTROLLER_BUTTON_LEFTSTICK) {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            mode_ = (mode_ == ui_mode::numpad) ? ui_mode::game : ui_mode::numpad;
            update_overlay_locked();
            return;
        }

        ui_mode current = ui_mode::game;
        {
            std::lock_guard<std::mutex> guard(ui_mutex_);
            current = mode_;
        }

        if (current == ui_mode::menu) {
            if (!pressed) {
                return;
            }
            if (button == SDL_CONTROLLER_BUTTON_DPAD_UP) {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                if (!apps_.empty()) {
                    selected_app_ = (selected_app_ - 1 + static_cast<int>(apps_.size())) % static_cast<int>(apps_.size());
                    update_overlay_locked();
                }
            } else if (button == SDL_CONTROLLER_BUTTON_DPAD_DOWN) {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                if (!apps_.empty()) {
                    selected_app_ = (selected_app_ + 1) % static_cast<int>(apps_.size());
                    update_overlay_locked();
                }
            } else if (button == SDL_CONTROLLER_BUTTON_A) {
                launch_selected_app();
            } else if (button == SDL_CONTROLLER_BUTTON_Y) {
                show_system_apps_ = !show_system_apps_;
                refresh_app_list();
            } else if (button == SDL_CONTROLLER_BUTTON_B && app_running_.load()) {
                std::lock_guard<std::mutex> guard(ui_mutex_);
                mode_ = ui_mode::game;
            }
            return;
        }

        if (current == ui_mode::numpad) {
            const auto &keys = overlay_ui::numpad_keys();
            const int total = static_cast<int>(keys.size());
            if (button == SDL_CONTROLLER_BUTTON_A) {
                send_symbian_key(keys[static_cast<std::size_t>(numpad_cursor_)].symbian_scan_code, pressed);
                return;
            }
            if (!pressed) {
                return;
            }
            std::lock_guard<std::mutex> guard(ui_mutex_);
            if (button == SDL_CONTROLLER_BUTTON_B) {
                mode_ = ui_mode::game;
            } else if (button == SDL_CONTROLLER_BUTTON_DPAD_LEFT) {
                numpad_cursor_ = (numpad_cursor_ + total - 1) % total;
            } else if (button == SDL_CONTROLLER_BUTTON_DPAD_RIGHT) {
                numpad_cursor_ = (numpad_cursor_ + 1) % total;
            } else if (button == SDL_CONTROLLER_BUTTON_DPAD_UP) {
                numpad_cursor_ = (numpad_cursor_ + total - 4) % total;
            } else if (button == SDL_CONTROLLER_BUTTON_DPAD_DOWN) {
                numpad_cursor_ = (numpad_cursor_ + 4) % total;
            }
            update_overlay_locked();
            return;
        }

        send_symbian_key(map_controller_button_to_symbian(button), pressed);
    }

    void app::handle_controller_axis(SDL_GameControllerAxis axis, Sint16 value) {
        constexpr Sint16 DEADZONE = 14000;
        if (axis == SDL_CONTROLLER_AXIS_LEFTX) {
            const bool left = value < -DEADZONE;
            const bool right = value > DEADZONE;
            if (left != stick_left_) {
                stick_left_ = left;
                handle_controller_button(SDL_CONTROLLER_BUTTON_DPAD_LEFT, left);
            }
            if (right != stick_right_) {
                stick_right_ = right;
                handle_controller_button(SDL_CONTROLLER_BUTTON_DPAD_RIGHT, right);
            }
        } else if (axis == SDL_CONTROLLER_AXIS_LEFTY) {
            const bool up = value < -DEADZONE;
            const bool down = value > DEADZONE;
            if (up != stick_up_) {
                stick_up_ = up;
                handle_controller_button(SDL_CONTROLLER_BUTTON_DPAD_UP, up);
            }
            if (down != stick_down_) {
                stick_down_ = down;
                handle_controller_button(SDL_CONTROLLER_BUTTON_DPAD_DOWN, down);
            }
        } else if (axis == SDL_CONTROLLER_AXIS_TRIGGERLEFT) {
            static bool l2_down = false;
            const bool now = value > 16000;
            if (now != l2_down) {
                l2_down = now;
                send_symbian_key(epoc::std_key_nkp_asterisk, now);
            }
        } else if (axis == SDL_CONTROLLER_AXIS_TRIGGERRIGHT) {
            static bool r2_down = false;
            const bool now = value > 16000;
            if (now != r2_down) {
                r2_down = now;
                send_symbian_key(epoc::std_key_hash, now);
            }
        }
    }

    void app::poll_events() {
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {
            switch (ev.type) {
            case SDL_QUIT:
                quit_.store(true);
                break;

            case SDL_WINDOWEVENT:
                if (ev.window.event == SDL_WINDOWEVENT_SIZE_CHANGED
                    || ev.window.event == SDL_WINDOWEVENT_RESIZED) {
                    int dw = 0;
                    int dh = 0;
#ifdef EKA2L1_HAS_METAL
                    if (use_metal_) {
                        SDL_Metal_GetDrawableSize(window_, &dw, &dh);
                    } else
#endif
                    {
                        SDL_GL_GetDrawableSize(window_, &dw, &dh);
                    }
                    if (dw > 0 && dh > 0) {
                        fb_width_.store(dw);
                        fb_height_.store(dh);
                        if (graphics_driver_) {
                            graphics_driver_->update_surface_size(eka2l1::vec2(dw, dh));
                        }
                    }
                }
                break;

            case SDL_KEYDOWN:
                handle_key_event(ev.key, true);
                break;

            case SDL_KEYUP:
                handle_key_event(ev.key, false);
                break;

            case SDL_CONTROLLERDEVICEADDED:
                open_first_controller();
                break;

            case SDL_CONTROLLERDEVICEREMOVED:
                if (controller_ && SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(controller_)) == ev.cdevice.which) {
                    SDL_GameControllerClose(controller_);
                    controller_ = nullptr;
                    open_first_controller();
                }
                break;

            case SDL_CONTROLLERBUTTONDOWN:
                handle_controller_button(static_cast<SDL_GameControllerButton>(ev.cbutton.button), true);
                break;

            case SDL_CONTROLLERBUTTONUP:
                handle_controller_button(static_cast<SDL_GameControllerButton>(ev.cbutton.button), false);
                break;

            case SDL_CONTROLLERAXISMOTION:
                handle_controller_axis(static_cast<SDL_GameControllerAxis>(ev.caxis.axis), ev.caxis.value);
                break;

            default:
                break;
            }
        }
    }

    int app::run() {
        if (!init_sdl()) {
            return 1;
        }
        if (!init_emulator()) {
            return 1;
        }

        const auto start_time = std::chrono::steady_clock::now();
        while (!quit_.load()) {
            poll_events();
            handle_pending_menu_action();
            draw_menu_frame_if_idle();

            if (opts_.test_seconds > 0) {
                const auto elapsed = std::chrono::duration_cast<std::chrono::seconds>(
                    std::chrono::steady_clock::now() - start_time).count();
                if (elapsed >= opts_.test_seconds) {
                    LOG_INFO(FRONTEND_CMDLINE, "Smoke test duration ({}s) completed cleanly (rendered_frames={}, game_frames={}), exiting.",
                        opts_.test_seconds, rendered_frames_.load(), game_frames_.load());
                    quit_.store(true);
                    break;
                }
            }

            SDL_Delay(16);
        }

        shutdown_emulator();
        shutdown_sdl();
        return 0;
    }
}
