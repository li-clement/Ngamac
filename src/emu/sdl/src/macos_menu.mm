/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "macos_menu.h"

#import <AppKit/AppKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

namespace eka2l1::sdl_frontend {
    namespace {
        std::function<void(menu_action)> g_menu_callback;
    }
}

@interface EkaMacOSMenuTarget : NSObject
- (void)onOpenRom:(id)sender;
- (void)onOpenSysOrSis:(id)sender;
- (void)onOpenMmcFolder:(id)sender;
@end

@implementation EkaMacOSMenuTarget
- (void)onOpenRom:(id)sender {
    (void)sender;
    if (eka2l1::sdl_frontend::g_menu_callback) {
        eka2l1::sdl_frontend::g_menu_callback(eka2l1::sdl_frontend::menu_action::open_rom);
    }
}

- (void)onOpenSysOrSis:(id)sender {
    (void)sender;
    if (eka2l1::sdl_frontend::g_menu_callback) {
        eka2l1::sdl_frontend::g_menu_callback(eka2l1::sdl_frontend::menu_action::open_sys_or_sis);
    }
}

- (void)onOpenMmcFolder:(id)sender {
    (void)sender;
    if (eka2l1::sdl_frontend::g_menu_callback) {
        eka2l1::sdl_frontend::g_menu_callback(eka2l1::sdl_frontend::menu_action::open_mmc_folder);
    }
}
@end

namespace eka2l1::sdl_frontend {
    namespace {
        EkaMacOSMenuTarget *g_menu_target = nil;
        NSMenuItem *g_file_menu_item = nil;

        static std::string run_open_panel(NSString *title, NSString *prompt,
            BOOL can_choose_files, BOOL can_choose_dirs, NSArray<NSString *> *extensions) {
            @autoreleasepool {
                NSOpenPanel *panel = [NSOpenPanel openPanel];
                [panel setTitle:title];
                [panel setPrompt:prompt];
                [panel setCanChooseFiles:can_choose_files];
                [panel setCanChooseDirectories:can_choose_dirs];
                [panel setAllowsMultipleSelection:NO];
                [panel setResolvesAliases:YES];

                if (extensions && [extensions count] > 0) {
                    if (@available(macOS 11.0, *)) {
                        NSMutableArray<UTType *> *types = [NSMutableArray arrayWithCapacity:[extensions count]];
                        for (NSString *ext in extensions) {
                            UTType *ut = [UTType typeWithFilenameExtension:ext];
                            if (ut) {
                                [types addObject:ut];
                            }
                        }
                        if ([types count] > 0) {
                            [panel setAllowedContentTypes:types];
                        }
                    }
                    [panel setAllowsOtherFileTypes:YES];
                }

                const NSModalResponse resp = [panel runModal];
                if (resp == NSModalResponseOK) {
                    NSURL *url = [[panel URLs] firstObject];
                    if (url && [url isFileURL]) {
                        const char *path = [[url path] UTF8String];
                        if (path) {
                            return std::string(path);
                        }
                    }
                }
                return {};
            }
        }
    }

    void install_macos_file_menu(std::function<void(menu_action)> on_action) {
        @autoreleasepool {
            g_menu_callback = std::move(on_action);

            NSMenu *main_menu = [NSApp mainMenu];
            if (!main_menu) {
                main_menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
                [NSApp setMainMenu:main_menu];
            }

            if (g_file_menu_item) {
                if ([main_menu indexOfItem:g_file_menu_item] != -1) {
                    [main_menu removeItem:g_file_menu_item];
                }
                [g_file_menu_item release];
                g_file_menu_item = nil;
            }

            if (!g_menu_target) {
                g_menu_target = [[EkaMacOSMenuTarget alloc] init];
            }

            NSMenu *file_submenu = [[[NSMenu alloc] initWithTitle:@"文件"] autorelease];

            NSMenuItem *rom_item = [[[NSMenuItem alloc] initWithTitle:@"选择 ROM 文件 (SYM.ROM / SYS.ROM)…"
                                                               action:@selector(onOpenRom:)
                                                        keyEquivalent:@"o"] autorelease];
            [rom_item setTarget:g_menu_target];
            [file_submenu addItem:rom_item];

            NSMenuItem *sys_item = [[[NSMenuItem alloc] initWithTitle:@"选择 SYS / RPKG / SIS 文件…"
                                                               action:@selector(onOpenSysOrSis:)
                                                        keyEquivalent:@"i"] autorelease];
            [sys_item setTarget:g_menu_target];
            [file_submenu addItem:sys_item];

            [file_submenu addItem:[NSMenuItem separatorItem]];

            NSMenuItem *mmc_item = [[[NSMenuItem alloc] initWithTitle:@"选择游戏卡目录 (MMC / E: 盘)…"
                                                               action:@selector(onOpenMmcFolder:)
                                                        keyEquivalent:@"O"] autorelease];
            [mmc_item setKeyEquivalentModifierMask:(NSEventModifierFlagCommand | NSEventModifierFlagShift)];
            [mmc_item setTarget:g_menu_target];
            [file_submenu addItem:mmc_item];

            g_file_menu_item = [[NSMenuItem alloc] initWithTitle:@"文件" action:nil keyEquivalent:@""];
            [g_file_menu_item setSubmenu:file_submenu];

            const NSInteger insert_idx = ([main_menu numberOfItems] >= 1) ? 1 : 0;
            [main_menu insertItem:g_file_menu_item atIndex:insert_idx];
        }
    }

    void uninstall_macos_file_menu() {
        @autoreleasepool {
            g_menu_callback = nullptr;
            NSMenu *main_menu = [NSApp mainMenu];
            if (g_file_menu_item) {
                if (main_menu && [main_menu indexOfItem:g_file_menu_item] != -1) {
                    [main_menu removeItem:g_file_menu_item];
                }
                [g_file_menu_item release];
                g_file_menu_item = nil;
            }
            if (g_menu_target) {
                [g_menu_target release];
                g_menu_target = nil;
            }
        }
    }

    std::string show_open_rom_dialog() {
        return run_open_panel(@"选择 ROM 文件 (SYM.ROM / SYS.ROM)", @"选择",
            YES, NO, @[ @"rom", @"ROM" ]);
    }

    std::string show_open_sys_or_sis_dialog() {
        return run_open_panel(@"选择 SYS / RPKG / SIS 文件", @"选择",
            YES, NO, @[ @"rom", @"ROM", @"sys", @"SYS", @"rpkg", @"RPKG", @"sis", @"SIS", @"sisx", @"SISX" ]);
    }

    std::string show_open_mmc_folder_dialog() {
        return run_open_panel(@"选择游戏卡目录 (MMC / E: 盘)", @"挂载",
            NO, YES, nil);
    }
}
