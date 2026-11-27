// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
const builtin = @import("builtin");

const FILE = anyopaque;
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
extern "c" fn fread(ptr: [*]u8, size: usize, nmemb: usize, stream: *FILE) usize;
extern "c" fn fclose(stream: *FILE) c_int;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

const win = if (builtin.os.tag == .windows) struct {
    const HKEY = ?*anyopaque;
    const HANDLE = ?*anyopaque;
    const HKEY_CURRENT_USER: HKEY = @ptrFromInt(0x80000001);
    const KEY_READ: u32 = 0x20019;
    const ERROR_SUCCESS: i32 = 0;
    const INVALID_FILE_ATTRIBUTES: u32 = 0xFFFFFFFF;
    const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;
    const CSIDL_PERSONAL: i32 = 0x0005;

    const STARTUPINFOA = extern struct {
        cb: u32,
        lpReserved: ?[*:0]u8,
        lpDesktop: ?[*:0]u8,
        lpTitle: ?[*:0]u8,
        dwX: u32,
        dwY: u32,
        dwXSize: u32,
        dwYSize: u32,
        dwXCountChars: u32,
        dwYCountChars: u32,
        dwFillAttribute: u32,
        dwFlags: u32,
        wShowWindow: u16,
        cbReserved2: u16,
        lpReserved2: ?*u8,
        hStdInput: HANDLE,
        hStdOutput: HANDLE,
        hStdError: HANDLE,
    };

    const PROCESS_INFORMATION = extern struct {
        hProcess: HANDLE,
        hThread: HANDLE,
        dwProcessId: u32,
        dwThreadId: u32,
    };

    extern "kernel32" fn GetFileAttributesA(lpFileName: [*:0]const u8) callconv(.winapi) u32;
    extern "kernel32" fn CreateProcessA(
        lpApplicationName: ?[*:0]const u8,
        lpCommandLine: ?[*:0]u8,
        lpProcessAttributes: ?*anyopaque,
        lpThreadAttributes: ?*anyopaque,
        bInheritHandles: i32,
        dwCreationFlags: u32,
        lpEnvironment: ?*anyopaque,
        lpCurrentDirectory: ?[*:0]const u8,
        lpStartupInfo: *STARTUPINFOA,
        lpProcessInformation: *PROCESS_INFORMATION,
    ) callconv(.winapi) i32;
    extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) i32;
    extern "advapi32" fn RegOpenKeyExA(
        hKey: HKEY,
        lpSubKey: [*:0]const u8,
        ulOptions: u32,
        samDesired: u32,
        phkResult: *HKEY,
    ) callconv(.winapi) i32;
    extern "advapi32" fn RegQueryValueExA(
        hKey: HKEY,
        lpValueName: [*:0]const u8,
        lpReserved: ?*u32,
        lpType: ?*u32,
        lpData: ?[*]u8,
        lpcbData: ?*u32,
    ) callconv(.winapi) i32;
    extern "advapi32" fn RegCloseKey(hKey: HKEY) callconv(.winapi) i32;
    extern "shell32" fn SHGetFolderPathA(
        hwnd: ?*anyopaque,
        csidl: i32,
        hToken: HANDLE,
        dwFlags: u32,
        pszPath: [*]u8,
    ) callconv(.winapi) i32;
} else struct {};

const posix = if (builtin.os.tag != .windows) struct {
    const DIR = anyopaque;
    const F_OK: c_int = 0;
    extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
    extern "c" fn opendir(name: [*:0]const u8) ?*DIR;
    extern "c" fn closedir(dirp: *DIR) c_int;
    extern "c" fn fork() c_int;
    extern "c" fn waitpid(pid: c_int, status: ?*c_int, options: c_int) c_int;
    extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
    extern "c" fn _exit(status: c_int) noreturn;
} else struct {};

const bufPrintZ = @import("root.zig").bufPrintZ;

pub fn fileExists(path_z: [*:0]const u8) bool {
    if (builtin.os.tag == .windows) {
        const attr = win.GetFileAttributesA(path_z);
        return attr != win.INVALID_FILE_ATTRIBUTES and (attr & win.FILE_ATTRIBUTE_DIRECTORY) == 0;
    } else {
        return posix.access(path_z, posix.F_OK) == 0;
    }
}

pub fn dirExists(path_z: [*:0]const u8) bool {
    if (builtin.os.tag == .windows) {
        const attr = win.GetFileAttributesA(path_z);
        return attr != win.INVALID_FILE_ATTRIBUTES and (attr & win.FILE_ATTRIBUTE_DIRECTORY) != 0;
    } else {
        const d = posix.opendir(path_z) orelse return false;
        _ = posix.closedir(d);
        return true;
    }
}

pub fn findSteamRoot(buf: []u8) ?[]const u8 {
    if (builtin.os.tag == .windows) {
        var hkey: win.HKEY = null;
        if (win.RegOpenKeyExA(win.HKEY_CURRENT_USER, "Software\\Valve\\Steam", 0, win.KEY_READ, &hkey) == win.ERROR_SUCCESS) {
            defer _ = win.RegCloseKey(hkey);
            var val_len: u32 = @intCast(buf.len - 1);
            var reg_type: u32 = 0;
            if (win.RegQueryValueExA(hkey, "SteamPath", null, &reg_type, buf.ptr, &val_len) == win.ERROR_SUCCESS and val_len > 1) {
                const s = std.mem.trimEnd(u8, buf[0..val_len], "\x00");
                if (s.len > 0) return s;
            }
        }
        const fallbacks = [_][:0]const u8{
            "C:\\Program Files (x86)\\Steam",
            "C:\\Program Files\\Steam",
        };
        for (fallbacks) |fb| {
            if (dirExists(fb.ptr)) {
                @memcpy(buf[0..fb.len], fb);
                buf[fb.len] = 0;
                return buf[0..fb.len];
            }
        }
        return null;
    } else {
        const home_ptr = getenv("HOME") orelse return null;
        const home = std.mem.span(home_ptr);
        const rels = [_][]const u8{
            ".local/share/Steam",
            ".steam/steam",
            ".var/app/com.valvesoftware.Steam/.local/share/Steam",
            ".var/app/com.valvesoftware.Steam/.steam/steam",
        };
        for (rels) |rel| {
            const p = bufPrintZ(buf, "{s}/{s}", .{ home, rel }) catch continue;
            if (dirExists(p.ptr)) return p;
        }
        return null;
    }
}

pub fn findSteamClientLib(buf: []u8) ?[]const u8 {
    var root_buf: [512]u8 = undefined;
    if (builtin.os.tag == .windows) {
        const root = findSteamRoot(&root_buf) orelse return null;
        const p = bufPrintZ(buf, "{s}\\steamclient64.dll", .{root}) catch return null;
        return if (fileExists(p.ptr)) p else null;
    } else {
        const home_ptr = getenv("HOME") orelse return null;
        const home = std.mem.span(home_ptr);
        const rels = [_][]const u8{
            ".steam/sdk64/steamclient.so",
            ".local/share/Steam/linux64/steamclient.so",
            ".steam/steam/linux64/steamclient.so",
            ".var/app/com.valvesoftware.Steam/.steam/sdk64/steamclient.so",
            ".var/app/com.valvesoftware.Steam/.local/share/Steam/linux64/steamclient.so",
            ".var/app/com.valvesoftware.Steam/.steam/steam/linux64/steamclient.so",
        };
        for (rels) |rel| {
            const p = bufPrintZ(buf, "{s}/{s}", .{ home, rel }) catch continue;
            if (fileExists(p.ptr)) return p;
        }
        return null;
    }
}

/// Extracts the next `"path"` value from Steam's `libraryfolders.vdf` (drive- and mount-agnostic).
pub fn nextVdfPathValue(content: []const u8, cursor: *usize, out_buf: []u8) ?[]const u8 {
    while (cursor.* < content.len) {
        const start = cursor.*;
        const line_rel_end = std.mem.indexOfScalar(u8, content[start..], '\n') orelse (content.len - start);
        const line = std.mem.trim(u8, content[start .. start + line_rel_end], " \t\r");
        cursor.* = start + line_rel_end + @as(usize, if (start + line_rel_end < content.len) 1 else 0);

        if (line.len < 8 or line[0] != '"') continue;
        const key_end = std.mem.indexOfScalarPos(u8, line, 1, '"') orelse continue;
        const key = line[1..key_end];
        if (!std.ascii.eqlIgnoreCase(key, "path")) continue;

        const rest = std.mem.trimStart(u8, line[key_end + 1 ..], " \t");
        if (rest.len < 2 or rest[0] != '"') continue;

        var out_len: usize = 0;
        var i: usize = 1;
        while (i < rest.len) : (i += 1) {
            const ch = rest[i];
            if (ch == '\\' and i + 1 < rest.len) {
                i += 1;
                if (out_len < out_buf.len) {
                    out_buf[out_len] = rest[i];
                    out_len += 1;
                }
                continue;
            }
            if (ch == '"') {
                if (out_len > 0) return out_buf[0..out_len];
                break;
            }
            if (out_len < out_buf.len) {
                out_buf[out_len] = ch;
                out_len += 1;
            }
        }
    }
    return null;
}

fn gameLogMtime(dir_path: []const u8) ?i64 {
    var log_buf: [600]u8 = undefined;
    const sep = if (builtin.os.tag == .windows) "\\" else "/";
    const log_path = bufPrintZ(&log_buf, "{s}{s}logs{s}game.log", .{ dir_path, sep, sep }) catch return null;
    if (!fileExists(log_path.ptr)) return null;
    if (builtin.os.tag == .linux) {
        var stx: std.os.linux.Statx = std.mem.zeroes(std.os.linux.Statx);
        const rc = std.os.linux.statx(std.os.linux.AT.FDCWD, log_path.ptr, 0, .{ .MTIME = true }, &stx);
        if (std.os.linux.errno(rc) == .SUCCESS and stx.mask.MTIME) {
            return stx.mtime.sec;
        }
    }
    return 1;
}

const DirBest = struct {
    best_log_buf: [512]u8 = undefined,
    best_log_len: usize = 0,
    best_log_mtime: i64 = -1,
    fallback_buf: [512]u8 = undefined,
    fallback_len: usize = 0,

    fn consider(self: *DirBest, cand: [:0]const u8) void {
        if (!dirExists(cand.ptr)) return;
        if (gameLogMtime(cand)) |mtime| {
            if (cand.len < self.best_log_buf.len and (self.best_log_len == 0 or mtime > self.best_log_mtime)) {
                @memcpy(self.best_log_buf[0..cand.len], cand);
                self.best_log_buf[cand.len] = 0;
                self.best_log_len = cand.len;
                self.best_log_mtime = mtime;
            }
            return;
        }
        if (self.fallback_len == 0 and cand.len < self.fallback_buf.len) {
            @memcpy(self.fallback_buf[0..cand.len], cand);
            self.fallback_buf[cand.len] = 0;
            self.fallback_len = cand.len;
        }
    }

    fn finish(self: *const DirBest, out_buf: []u8) ?[]const u8 {
        if (self.best_log_len > 0 and self.best_log_len < out_buf.len) {
            @memcpy(out_buf[0..self.best_log_len], self.best_log_buf[0..self.best_log_len]);
            out_buf[self.best_log_len] = 0;
            return out_buf[0..self.best_log_len];
        }
        if (self.fallback_len > 0 and self.fallback_len < out_buf.len) {
            @memcpy(out_buf[0..self.fallback_len], self.fallback_buf[0..self.fallback_len]);
            out_buf[self.fallback_len] = 0;
            return out_buf[0..self.fallback_len];
        }
        return null;
    }
};

pub fn findEu4UserDataDir(buf: []u8) ?[]const u8 {
    if (builtin.os.tag == .windows) {
        var docs: [260]u8 = std.mem.zeroes([260]u8);
        if (win.SHGetFolderPathA(null, win.CSIDL_PERSONAL, null, 0, &docs) == 0) {
            const docs_slice = std.mem.span(@as([*:0]const u8, @ptrCast(&docs)));
            const p = bufPrintZ(buf, "{s}\\Paradox Interactive\\Europa Universalis IV", .{docs_slice}) catch return null;
            if (dirExists(p.ptr)) return p;
        }
        if (getenv("USERPROFILE")) |home_ptr| {
            const home = std.mem.span(home_ptr);
            const cands = [_][]const u8{
                "OneDrive\\Documents\\Paradox Interactive\\Europa Universalis IV",
                "Documents\\Paradox Interactive\\Europa Universalis IV",
            };
            for (cands) |rel| {
                const p = bufPrintZ(buf, "{s}\\{s}", .{ home, rel }) catch continue;
                if (dirExists(p.ptr)) return p;
            }
        }
        return null;
    } else {
        const proton_docs_suffix = "pfx/drive_c/users/steamuser/Documents/Paradox Interactive/Europa Universalis IV";
        var cand_buf: [512]u8 = undefined;
        var best = DirBest{};

        // 1. Explicit XDG_DATA_HOME (native Linux EU4 on custom/arbitrary data mounts)
        if (getenv("XDG_DATA_HOME")) |xdg_ptr| {
            const xdg = std.mem.trimEnd(u8, std.mem.span(xdg_ptr), "/");
            if (xdg.len > 0) {
                if (bufPrintZ(&cand_buf, "{s}/Paradox Interactive/Europa Universalis IV", .{xdg})) |cand| {
                    best.consider(cand);
                } else |_| {}
            }
        }

        // 2. Explicit Proton compatdata path if provided in the environment
        if (getenv("STEAM_COMPAT_DATA_PATH")) |compat_ptr| {
            const compat = std.mem.trimEnd(u8, std.mem.span(compat_ptr), "/");
            if (compat.len > 0) {
                if (bufPrintZ(&cand_buf, "{s}/{s}", .{ compat, proton_docs_suffix })) |cand| {
                    best.consider(cand);
                } else |_| {}
            }
        }

        const home_ptr = getenv("HOME") orelse return best.finish(buf);
        const home = std.mem.span(home_ptr);

        // 3. Native Linux Paradox user data directories (standard, legacy, and Flatpak Steam native)
        const native_rels = [_][]const u8{
            ".local/share/Paradox Interactive/Europa Universalis IV",
            ".paradoxinteractive/Europa Universalis IV",
            ".var/app/com.valvesoftware.Steam/.local/share/Paradox Interactive/Europa Universalis IV",
        };
        for (native_rels) |rel| {
            const cand = bufPrintZ(&cand_buf, "{s}/{s}", .{ home, rel }) catch continue;
            best.consider(cand);
        }

        // 4. Steam Proton prefixes across all drives/mounts from Steam roots & libraryfolders.vdf
        const steam_roots = [_][]const u8{
            ".local/share/Steam",
            ".steam/steam",
            ".var/app/com.valvesoftware.Steam/.local/share/Steam",
            ".var/app/com.valvesoftware.Steam/.steam/steam",
        };
        const vdf_rels = [_][]const u8{
            "steamapps/libraryfolders.vdf",
            "config/libraryfolders.vdf",
        };

        var root_buf: [512]u8 = undefined;
        var vdf_path_buf: [512]u8 = undefined;
        var vdf_data: [32768]u8 = undefined;
        var lib_path_buf: [512]u8 = undefined;

        for (steam_roots) |root_rel| {
            const steam_root = bufPrintZ(&root_buf, "{s}/{s}", .{ home, root_rel }) catch continue;
            if (!dirExists(steam_root.ptr)) continue;

            if (bufPrintZ(&cand_buf, "{s}/steamapps/compatdata/236850/{s}", .{ steam_root, proton_docs_suffix })) |cand| {
                best.consider(cand);
            } else |_| {}

            for (vdf_rels) |vdf_rel| {
                const vdf_path = bufPrintZ(&vdf_path_buf, "{s}/{s}", .{ steam_root, vdf_rel }) catch continue;
                const fp = fopen(vdf_path.ptr, "rb") orelse continue;
                defer _ = fclose(fp);

                const n = fread(&vdf_data, 1, vdf_data.len, fp);
                if (n == 0) continue;

                var cursor: usize = 0;
                while (nextVdfPathValue(vdf_data[0..n], &cursor, &lib_path_buf)) |lib_raw| {
                    const lib = std.mem.trimEnd(u8, lib_raw, "/");
                    if (lib.len == 0) continue;
                    const cand = bufPrintZ(&cand_buf, "{s}/steamapps/compatdata/236850/{s}", .{ lib, proton_docs_suffix }) catch continue;
                    best.consider(cand);
                }
            }
        }

        return best.finish(buf);
    }
}

/// Parses EU4's game version from logs/game.log (e.g. "Game Version: EU4 v1.37.5.0 Inca").
pub fn parseGameLogVersion(content: []const u8, out_buf: []u8) ?[]const u8 {
    const marker = "Game Version:";
    const idx = std.mem.indexOf(u8, content, marker) orelse return null;
    const after = std.mem.trimStart(u8, content[idx + marker.len ..], " \t");
    const line_end = std.mem.indexOfAny(u8, after, "\r\n") orelse after.len;
    const line = std.mem.trim(u8, after[0..line_end], " \t");

    var it = std.mem.tokenizeAny(u8, line, " \t");
    while (it.next()) |tok| {
        const v = if (tok.len > 1 and (tok[0] == 'v' or tok[0] == 'V')) tok[1..] else tok;
        if (v.len >= 3 and v[0] >= '0' and v[0] <= '9' and std.mem.indexOfScalar(u8, v, '.') != null) {
            const n = @min(v.len, out_buf.len);
            @memcpy(out_buf[0..n], v[0..n]);
            return out_buf[0..n];
        }
    }
    return null;
}

pub fn readEu4GameVersion(user_data_dir: []const u8, out_buf: []u8) ?[]const u8 {
    var log_path_buf: [512]u8 = undefined;
    const sep = if (builtin.os.tag == .windows) "\\" else "/";
    const log_path = bufPrintZ(&log_path_buf, "{s}{s}logs{s}game.log", .{ user_data_dir, sep, sep }) catch return null;
    const fp = fopen(log_path.ptr, "rb") orelse return null;
    defer _ = fclose(fp);

    var file_buf: [1024]u8 = undefined;
    const n = fread(&file_buf, 1, file_buf.len, fp);
    if (n == 0) return null;
    return parseGameLogVersion(file_buf[0..n], out_buf);
}

pub fn launchEu4ViaSteam() void {
    if (builtin.os.tag == .windows) {
        var root_buf: [512]u8 = undefined;
        const root = findSteamRoot(&root_buf) orelse return;
        var cmd_buf: [600]u8 = undefined;
        const cmd = bufPrintZ(&cmd_buf, "\"{s}\\steam.exe\" -applaunch 236850", .{root}) catch return;
        var si = std.mem.zeroes(win.STARTUPINFOA);
        si.cb = @sizeOf(win.STARTUPINFOA);
        var pi = std.mem.zeroes(win.PROCESS_INFORMATION);
        if (win.CreateProcessA(null, @constCast(cmd.ptr), null, null, 0, 0, null, null, &si, &pi) != 0) {
            _ = win.CloseHandle(pi.hProcess);
            _ = win.CloseHandle(pi.hThread);
        }
    } else {
        const pid = posix.fork();
        if (pid == 0) {
            const pid2 = posix.fork();
            if (pid2 == 0) {
                const argv = [_:null]?[*:0]const u8{
                    "steam",
                    "-applaunch",
                    "236850",
                };
                _ = posix.execvp("steam", &argv);
                posix._exit(1);
            }
            posix._exit(0);
        } else if (pid > 0) {
            var status: c_int = 0;
            _ = posix.waitpid(pid, &status, 0);
        }
    }
}

test "parses EU4 game.log version string" {
    const sample =
        "[main.cpp:527]: \n" ++
        "Game Version: EU4 v1.37.5.0 Inca\n" ++
        "Configuration: Release\n";
    var buf: [32]u8 = undefined;
    const ver = parseGameLogVersion(sample, &buf).?;
    try std.testing.expectEqualStrings("1.37.5.0", ver);
}

test "extracts library paths from Steam libraryfolders.vdf across arbitrary mounts" {
    const vdf =
        "\"libraryfolders\"\n" ++
        "{\n" ++
        "\t\"0\"\n" ++
        "\t{\n" ++
        "\t\t\"path\"\t\t\"/mnt/primary/Steam\"\n" ++
        "\t\t\"label\"\t\t\"\"\n" ++
        "\t}\n" ++
        "\t\"1\"\n" ++
        "\t{\n" ++
        "\t\t\"path\"\t\t\"/media/games/Steam Library\"\n" ++
        "\t}\n" ++
        "}\n";
    var cursor: usize = 0;
    var out: [256]u8 = undefined;

    const p0 = nextVdfPathValue(vdf, &cursor, &out).?;
    try std.testing.expectEqualStrings("/mnt/primary/Steam", p0);

    const p1 = nextVdfPathValue(vdf, &cursor, &out).?;
    try std.testing.expectEqualStrings("/media/games/Steam Library", p1);

    try std.testing.expectEqual(@as(?[]const u8, null), nextVdfPathValue(vdf, &cursor, &out));
}
