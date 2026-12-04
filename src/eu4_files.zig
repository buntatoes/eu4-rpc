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
    const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(std.math.maxInt(usize));
    const HKEY_CURRENT_USER: HKEY = @ptrFromInt(0x80000001);
    const HKEY_LOCAL_MACHINE: HKEY = @ptrFromInt(0x80000002);
    const KEY_READ: u32 = 0x20019;
    const ERROR_SUCCESS: i32 = 0;
    const INVALID_FILE_ATTRIBUTES: u32 = 0xFFFFFFFF;
    const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;
    const FILE_ATTRIBUTE_NORMAL: u32 = 0x80;
    const CSIDL_PERSONAL: i32 = 0x0005;
    const GENERIC_READ: u32 = 0x80000000;
    const FILE_SHARE_READ: u32 = 0x00000001;
    const FILE_SHARE_WRITE: u32 = 0x00000002;
    const FILE_SHARE_DELETE: u32 = 0x00000004;
    const OPEN_EXISTING: u32 = 3;

    const STARTUPINFOW = extern struct {
        cb: u32,
        lpReserved: ?[*:0]u16,
        lpDesktop: ?[*:0]u16,
        lpTitle: ?[*:0]u16,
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

    extern "kernel32" fn GetFileAttributesW(lpFileName: [*:0]const u16) callconv(.winapi) u32;
    extern "kernel32" fn CreateFileW(
        lpFileName: [*:0]const u16,
        dwDesiredAccess: u32,
        dwShareMode: u32,
        lpSecurityAttributes: ?*anyopaque,
        dwCreationDisposition: u32,
        dwFlagsAndAttributes: u32,
        hTemplateFile: HANDLE,
    ) callconv(.winapi) HANDLE;
    extern "kernel32" fn ReadFile(
        hFile: HANDLE,
        lpBuffer: [*]u8,
        nNumberOfBytesToRead: u32,
        lpNumberOfBytesRead: *u32,
        lpOverlapped: ?*anyopaque,
    ) callconv(.winapi) i32;
    extern "kernel32" fn GetEnvironmentVariableW(
        lpName: [*:0]const u16,
        lpBuffer: [*]u16,
        nSize: u32,
    ) callconv(.winapi) u32;
    extern "kernel32" fn ExpandEnvironmentStringsW(
        lpSrc: [*:0]const u16,
        lpDst: [*]u16,
        nSize: u32,
    ) callconv(.winapi) u32;
    extern "kernel32" fn CreateProcessW(
        lpApplicationName: ?[*:0]const u16,
        lpCommandLine: ?[*:0]u16,
        lpProcessAttributes: ?*anyopaque,
        lpThreadAttributes: ?*anyopaque,
        bInheritHandles: i32,
        dwCreationFlags: u32,
        lpEnvironment: ?*anyopaque,
        lpCurrentDirectory: ?[*:0]const u16,
        lpStartupInfo: *STARTUPINFOW,
        lpProcessInformation: *PROCESS_INFORMATION,
    ) callconv(.winapi) i32;
    extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) i32;
    extern "advapi32" fn RegOpenKeyExW(
        hKey: HKEY,
        lpSubKey: [*:0]const u16,
        ulOptions: u32,
        samDesired: u32,
        phkResult: *HKEY,
    ) callconv(.winapi) i32;
    extern "advapi32" fn RegQueryValueExW(
        hKey: HKEY,
        lpValueName: [*:0]const u16,
        lpReserved: ?*u32,
        lpType: ?*u32,
        lpData: ?[*]u8,
        lpcbData: ?*u32,
    ) callconv(.winapi) i32;
    extern "advapi32" fn RegCloseKey(hKey: HKEY) callconv(.winapi) i32;
    extern "shell32" fn SHGetFolderPathW(
        hwnd: ?*anyopaque,
        csidl: i32,
        hToken: HANDLE,
        dwFlags: u32,
        pszPath: [*]u16,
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

pub fn utf8ToUtf16Z(src: []const u8, out: []u16) ?[:0]u16 {
    if (out.len == 0) return null;
    const needed = std.unicode.calcUtf16LeLen(src) catch return null;
    if (needed >= out.len) return null;
    const n = std.unicode.utf8ToUtf16Le(out[0 .. out.len - 1], src) catch return null;
    out[n] = 0;
    return out[0..n :0];
}

pub fn utf16ToUtf8(src: []const u16, out: []u8) ?[]const u8 {
    var it = std.unicode.Utf16LeIterator.init(src);
    var pos: usize = 0;
    while (it.nextCodepoint() catch return null) |cp| {
        const cp_len = std.unicode.utf8CodepointSequenceLength(cp) catch return null;
        if (pos + cp_len > out.len) return null;
        _ = std.unicode.utf8Encode(cp, out[pos..][0..cp_len]) catch return null;
        pos += cp_len;
    }
    return out[0..pos];
}

pub fn utf16Len(ptr: [*:0]const u16) usize {
    var i: usize = 0;
    while (ptr[i] != 0) : (i += 1) {}
    return i;
}

pub fn getEnvUtf8(name: [:0]const u8, out_buf: []u8) ?[]const u8 {
    if (builtin.os.tag == .windows) {
        var name_w: [128]u16 = undefined;
        const nw = utf8ToUtf16Z(name, &name_w) orelse return null;
        var val_w: [1024]u16 = undefined;
        const n = win.GetEnvironmentVariableW(nw.ptr, &val_w, val_w.len);
        if (n == 0 or n >= val_w.len) return null;
        return utf16ToUtf8(val_w[0..n], out_buf);
    } else {
        const p = getenv(name.ptr) orelse return null;
        const s = std.mem.span(p);
        if (s.len == 0 or s.len > out_buf.len) return null;
        @memcpy(out_buf[0..s.len], s);
        return out_buf[0..s.len];
    }
}

fn readWinRegString(root_key: if (builtin.os.tag == .windows) win.HKEY else void, subkey_u8: []const u8, value_u8: []const u8, out_buf: []u8) ?[]const u8 {
    if (builtin.os.tag != .windows) return null;
    var sk_w: [256]u16 = undefined;
    var val_w: [128]u16 = undefined;
    const sk = utf8ToUtf16Z(subkey_u8, &sk_w) orelse return null;
    const vn = utf8ToUtf16Z(value_u8, &val_w) orelse return null;

    var hkey: win.HKEY = null;
    if (win.RegOpenKeyExW(root_key, sk.ptr, 0, win.KEY_READ, &hkey) != win.ERROR_SUCCESS) return null;
    defer _ = win.RegCloseKey(hkey);

    var raw_w: [1024]u16 = std.mem.zeroes([1024]u16);
    var byte_len: u32 = @intCast((raw_w.len - 1) * 2);
    var reg_type: u32 = 0;
    if (win.RegQueryValueExW(hkey, vn.ptr, null, &reg_type, @ptrCast(&raw_w), &byte_len) != win.ERROR_SUCCESS or byte_len < 2) {
        return null;
    }

    var exp_w: [1024]u16 = std.mem.zeroes([1024]u16);
    const exp_n = win.ExpandEnvironmentStringsW(@ptrCast(&raw_w), &exp_w, exp_w.len);
    const src_slice = if (exp_n > 1 and exp_n <= exp_w.len)
        exp_w[0 .. exp_n - 1]
    else
        raw_w[0..utf16Len(@ptrCast(&raw_w))];

    const s = utf16ToUtf8(src_slice, out_buf) orelse return null;
    return if (s.len > 0) s else null;
}

fn normalizeWinPathInPlace(buf: []u8, len: usize) []const u8 {
    for (buf[0..len]) |*ch| {
        if (ch.* == '/') ch.* = '\\';
    }
    var trimmed_len = len;
    while (trimmed_len > 3 and buf[trimmed_len - 1] == '\\') : (trimmed_len -= 1) {}
    return buf[0..trimmed_len];
}

pub fn fileExists(path_z: [*:0]const u8) bool {
    const path = std.mem.span(path_z);
    if (builtin.os.tag == .windows) {
        var wbuf: [1024]u16 = undefined;
        const w = utf8ToUtf16Z(path, &wbuf) orelse return false;
        const attr = win.GetFileAttributesW(w.ptr);
        return attr != win.INVALID_FILE_ATTRIBUTES and (attr & win.FILE_ATTRIBUTE_DIRECTORY) == 0;
    } else {
        if (posix.access(path_z, posix.F_OK) != 0) return false;
        return !dirExists(path_z);
    }
}

pub fn dirExists(path_z: [*:0]const u8) bool {
    const path = std.mem.span(path_z);
    if (builtin.os.tag == .windows) {
        var wbuf: [1024]u16 = undefined;
        const w = utf8ToUtf16Z(path, &wbuf) orelse return false;
        const attr = win.GetFileAttributesW(w.ptr);
        return attr != win.INVALID_FILE_ATTRIBUTES and (attr & win.FILE_ATTRIBUTE_DIRECTORY) != 0;
    } else {
        const d = posix.opendir(path_z) orelse return false;
        _ = posix.closedir(d);
        return true;
    }
}

pub fn findSteamRoot(buf: []u8) ?[]const u8 {
    if (builtin.os.tag == .windows) {
        const reg_queries = [_]struct { root_key: win.HKEY, subkey: []const u8, val: []const u8 }{
            .{ .root_key = win.HKEY_CURRENT_USER, .subkey = "Software\\Valve\\Steam", .val = "SteamPath" },
            .{ .root_key = win.HKEY_LOCAL_MACHINE, .subkey = "SOFTWARE\\WOW6432Node\\Valve\\Steam", .val = "InstallPath" },
            .{ .root_key = win.HKEY_LOCAL_MACHINE, .subkey = "SOFTWARE\\Valve\\Steam", .val = "InstallPath" },
        };
        for (reg_queries) |q| {
            var tmp: [512]u8 = undefined;
            if (readWinRegString(q.root_key, q.subkey, q.val, &tmp)) |s| {
                const norm = normalizeWinPathInPlace(&tmp, s.len);
                if (bufPrintZ(buf, "{s}", .{norm})) |p| {
                    if (dirExists(p.ptr)) return p;
                } else |_| {}
            }
        }
        const fallbacks = [_][:0]const u8{
            "C:\\Program Files (x86)\\Steam",
            "C:\\Program Files\\Steam",
        };
        for (fallbacks) |fb| {
            if (dirExists(fb.ptr)) {
                return bufPrintZ(buf, "{s}", .{fb}) catch null;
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
        var docs_w: [512]u16 = std.mem.zeroes([512]u16);
        if (win.SHGetFolderPathW(null, win.CSIDL_PERSONAL, null, 0, &docs_w) == 0) {
            var docs_u8: [512]u8 = undefined;
            if (utf16ToUtf8(docs_w[0..utf16Len(@ptrCast(&docs_w))], &docs_u8)) |docs_slice| {
                const p = bufPrintZ(buf, "{s}\\Paradox Interactive\\Europa Universalis IV", .{docs_slice}) catch return null;
                if (dirExists(p.ptr)) return p;
            }
        }
        var home_buf: [512]u8 = undefined;
        if (getEnvUtf8("USERPROFILE", &home_buf)) |home| {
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
    var log_path_buf: [600]u8 = undefined;
    const sep = if (builtin.os.tag == .windows) "\\" else "/";
    const log_path = bufPrintZ(&log_path_buf, "{s}{s}logs{s}game.log", .{ user_data_dir, sep, sep }) catch return null;

    var file_buf: [16384]u8 = undefined;
    var n: usize = 0;
    if (builtin.os.tag == .windows) {
        var wbuf: [1024]u16 = undefined;
        const w = utf8ToUtf16Z(log_path, &wbuf) orelse return null;
        const h = win.CreateFileW(
            w.ptr,
            win.GENERIC_READ,
            win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
            null,
            win.OPEN_EXISTING,
            win.FILE_ATTRIBUTE_NORMAL,
            null,
        );
        if (h == win.INVALID_HANDLE_VALUE) return null;
        defer _ = win.CloseHandle(h);

        while (n < file_buf.len) {
            var got: u32 = 0;
            if (win.ReadFile(h, file_buf[n..].ptr, @intCast(file_buf.len - n), &got, null) == 0 or got == 0) break;
            n += got;
        }
    } else {
        const fp = fopen(log_path.ptr, "rb") orelse return null;
        defer _ = fclose(fp);
        n = fread(&file_buf, 1, file_buf.len, fp);
    }

    if (n == 0) return null;
    return parseGameLogVersion(file_buf[0..n], out_buf);
}

pub fn launchEu4ViaSteam() void {
    if (builtin.os.tag == .windows) {
        var root_buf: [512]u8 = undefined;
        const root = findSteamRoot(&root_buf) orelse return;
        var cmd_buf: [600]u8 = undefined;
        const cmd = bufPrintZ(&cmd_buf, "\"{s}\\steam.exe\" -applaunch 236850", .{root}) catch return;
        var cmd_w: [700]u16 = undefined;
        const cw = utf8ToUtf16Z(cmd, &cmd_w) orelse return;
        var si = std.mem.zeroes(win.STARTUPINFOW);
        si.cb = @sizeOf(win.STARTUPINFOW);
        var pi = std.mem.zeroes(win.PROCESS_INFORMATION);
        if (win.CreateProcessW(null, @constCast(cw.ptr), null, null, 0, 0, null, null, &si, &pi) != 0) {
            _ = win.CloseHandle(pi.hProcess);
            _ = win.CloseHandle(pi.hThread);
        }
    } else {
        const pid = posix.fork();
        if (pid == 0) {
            const pid2 = posix.fork();
            if (pid2 == 0) {
                const argv_steam = [_:null]?[*:0]const u8{ "steam", "-applaunch", "236850" };
                _ = posix.execvp("steam", &argv_steam);

                var home_buf: [512]u8 = undefined;
                if (getEnvUtf8("HOME", &home_buf)) |home| {
                    var sh_buf: [600]u8 = undefined;
                    const sh_rels = [_][]const u8{ ".local/share/Steam/steam.sh", ".steam/steam.sh" };
                    for (sh_rels) |rel| {
                        if (bufPrintZ(&sh_buf, "{s}/{s}", .{ home, rel })) |sh_path| {
                            if (fileExists(sh_path.ptr)) {
                                const argv_sh = [_:null]?[*:0]const u8{ sh_path.ptr, "-applaunch", "236850" };
                                _ = posix.execvp(sh_path.ptr, &argv_sh);
                            }
                        } else |_| {}
                    }
                }

                const argv_flatpak = [_:null]?[*:0]const u8{
                    "flatpak",
                    "run",
                    "com.valvesoftware.Steam",
                    "-applaunch",
                    "236850",
                };
                _ = posix.execvp("flatpak", &argv_flatpak);

                const argv_xdg = [_:null]?[*:0]const u8{ "xdg-open", "steam://rungameid/236850" };
                _ = posix.execvp("xdg-open", &argv_xdg);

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

test "fileExists rejects directories on Linux" {
    if (builtin.os.tag == .windows) return;
    try std.testing.expect(dirExists("/tmp"));
    try std.testing.expect(!fileExists("/tmp"));
}

test "utf8ToUtf16Z and utf16ToUtf8 return null instead of panicking on overflow" {
    var small_w: [4]u16 = undefined;
    try std.testing.expectEqual(@as(?[:0]u16, null), utf8ToUtf16Z("abcd", &small_w));
    const exact_w = utf8ToUtf16Z("abc", &small_w).?;
    try std.testing.expectEqual(@as(usize, 3), exact_w.len);

    // Multi-byte UTF-8 (3-byte CJK + 4-byte emoji)
    const unicode_src = "日本🎮";
    var wide_buf: [16]u16 = undefined;
    const wide = utf8ToUtf16Z(unicode_src, &wide_buf).?;
    try std.testing.expectEqual(@as(usize, 4), wide.len);

    var tiny_u8: [5]u8 = undefined;
    try std.testing.expectEqual(@as(?[]const u8, null), utf16ToUtf8(wide, &tiny_u8));

    var exact_u8: [10]u8 = undefined;
    const roundtrip = utf16ToUtf8(wide, &exact_u8).?;
    try std.testing.expectEqualStrings(unicode_src, roundtrip);

    // Invalid UTF-8 and unpaired UTF-16 surrogate
    try std.testing.expectEqual(@as(?[:0]u16, null), utf8ToUtf16Z(&[_]u8{ 0xFF, 0xFE }, &wide_buf));
    try std.testing.expectEqual(@as(?[]const u8, null), utf16ToUtf8(&[_]u16{0xD800}, &exact_u8));
}
