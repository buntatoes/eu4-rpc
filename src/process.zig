// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
const builtin = @import("builtin");

const win = if (builtin.os.tag == .windows) struct {
    const HANDLE = ?*anyopaque;
    const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(std.math.maxInt(usize));
    const TH32CS_SNAPPROCESS: u32 = 0x00000002;

    const PROCESSENTRY32 = extern struct {
        dwSize: u32,
        cntUsage: u32,
        th32ProcessID: u32,
        th32DefaultHeapID: usize,
        th32ModuleID: u32,
        cntThreads: u32,
        th32ParentProcessID: u32,
        pcPriClassBase: i32,
        dwFlags: u32,
        szExeFile: [260]u8,
    };

    extern "kernel32" fn CreateToolhelp32Snapshot(dwFlags: u32, th32ProcessID: u32) callconv(.winapi) HANDLE;
    extern "kernel32" fn Process32First(hSnapshot: HANDLE, lppe: *PROCESSENTRY32) callconv(.winapi) i32;
    extern "kernel32" fn Process32Next(hSnapshot: HANDLE, lppe: *PROCESSENTRY32) callconv(.winapi) i32;
    extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) i32;
} else struct {};

const posix = if (builtin.os.tag != .windows) struct {
    const DIR = anyopaque;
    const FILE = anyopaque;
    const Dirent = extern struct {
        d_ino: u64,
        d_off: i64,
        d_reclen: u16,
        d_type: u8,
        d_name: [256]u8,
    };
    extern "c" fn opendir(name: [*:0]const u8) ?*DIR;
    extern "c" fn readdir(dirp: *DIR) ?*Dirent;
    extern "c" fn closedir(dirp: *DIR) c_int;
    extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
    extern "c" fn fread(ptr: [*]u8, size: usize, nmemb: usize, stream: *FILE) usize;
    extern "c" fn fclose(stream: *FILE) c_int;
} else struct {};

/// Native zero-subprocess process watcher.
/// Windows: CreateToolhelp32Snapshot (zero console popups, zero memory reading).
/// Linux:   /proc/<pid>/comm and /proc/<pid>/cmdline scan (supports native Linux and Steam Proton / Wine).
fn basenameAny(path: []const u8) []const u8 {
    var start: usize = 0;
    for (path, 0..) |c, i| {
        if (c == '/' or c == '\\') {
            start = i + 1;
        }
    }
    return path[start..];
}

fn trimArg(arg: []const u8) []const u8 {
    return std.mem.trim(u8, arg, " \t\r\n\"'");
}

fn isBoundaryBefore(ch: u8) bool {
    return ch == '/' or ch == '\\' or ch == '"' or ch == '\'';
}

fn isBoundaryAfter(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '"' or ch == '\'';
}

/// Checks whether a single argv element refers to `target_exe` (e.g. `eu4.exe`) or `target_no_exe` (`eu4`),
/// including Wine/Proton command lines where argv[0] contains a Windows path plus flags
/// (e.g. `Z:\path with spaces\Europa Universalis IV\eu4.exe -skiplauncher`).
pub fn argMatchesTarget(raw_arg: []const u8, target_exe: []const u8, target_no_exe: []const u8, allow_no_exe: bool) bool {
    const arg = trimArg(raw_arg);
    if (arg.len == 0) return false;

    const base = basenameAny(arg);
    if (std.ascii.eqlIgnoreCase(base, target_exe)) return true;
    if (allow_no_exe and std.ascii.eqlIgnoreCase(base, target_no_exe)) return true;

    // Handle Wine/Proton single-string argv with trailing flags after `.exe`
    if (target_exe.len > 0 and arg.len > target_exe.len) {
        var i: usize = 0;
        while (i + target_exe.len <= arg.len) : (i += 1) {
            if (std.ascii.eqlIgnoreCase(arg[i .. i + target_exe.len], target_exe)) {
                const ok_before = (i == 0) or isBoundaryBefore(arg[i - 1]);
                const end = i + target_exe.len;
                const ok_after = (end == arg.len) or isBoundaryAfter(arg[end]);
                if (ok_before and ok_after) {
                    return true;
                }
            }
        }
    }
    return false;
}

fn isWineOrSteamWrapper(argv0: []const u8) bool {
    const base = basenameAny(trimArg(argv0));
    const wrappers = [_][]const u8{
        "wine",
        "wine64",
        "wine-preloader",
        "wine64-preloader",
        "proton",
        "reaper",
        "pressure-vessel-adverb",
        "srt-bwrap",
    };
    for (wrappers) |w| {
        if (std.ascii.eqlIgnoreCase(base, w)) return true;
    }
    return false;
}

fn isPythonExe(argv0: []const u8) bool {
    const base = basenameAny(trimArg(argv0));
    return std.ascii.eqlIgnoreCase(base, "python") or
        std.ascii.eqlIgnoreCase(base, "python3") or
        std.ascii.startsWithIgnoreCase(base, "python3.");
}

/// Checks a NUL-delimited Linux `/proc/<pid>/cmdline` buffer against `target_exe` (e.g. `eu4.exe`).
/// Drive- and mount-agnostic; avoids false positives from launchers, shells, or `eu4-rpc` itself.
pub fn cmdlineMatchesTarget(cmdline: []const u8, target_exe: []const u8) bool {
    if (cmdline.len == 0) return false;

    const target_no_exe = if (std.mem.endsWith(u8, target_exe, ".exe"))
        target_exe[0 .. target_exe.len - 4]
    else
        target_exe;

    var it = std.mem.splitScalar(u8, cmdline, 0);
    const argv0 = it.next() orelse return false;
    if (argv0.len == 0) return false;

    if (argMatchesTarget(argv0, target_exe, target_no_exe, true)) {
        return true;
    }

    if (isWineOrSteamWrapper(argv0)) {
        const allow_no_exe = blk: {
            const base = basenameAny(trimArg(argv0));
            break :blk std.ascii.eqlIgnoreCase(base, "reaper") or
                std.ascii.eqlIgnoreCase(base, "pressure-vessel-adverb") or
                std.ascii.eqlIgnoreCase(base, "srt-bwrap");
        };
        while (it.next()) |arg| {
            if (arg.len == 0 or arg[0] == '-') continue;
            if (argMatchesTarget(arg, target_exe, target_no_exe, allow_no_exe)) {
                return true;
            }
        }
        return false;
    }

    if (isPythonExe(argv0)) {
        var saw_proton = false;
        while (it.next()) |arg| {
            if (arg.len == 0 or arg[0] == '-') continue;
            const base = basenameAny(trimArg(arg));
            if (std.ascii.eqlIgnoreCase(base, "proton") or std.ascii.eqlIgnoreCase(base, "proton.py")) {
                saw_proton = true;
                continue;
            }
            if (saw_proton and argMatchesTarget(arg, target_exe, target_no_exe, false)) {
                return true;
            }
        }
    }

    return false;
}

pub fn processRunning(target_exe: []const u8) bool {
    if (builtin.os.tag == .windows) {
        const snap = win.CreateToolhelp32Snapshot(win.TH32CS_SNAPPROCESS, 0);
        if (snap == win.INVALID_HANDLE_VALUE) return false;
        defer _ = win.CloseHandle(snap);

        var entry = std.mem.zeroes(win.PROCESSENTRY32);
        entry.dwSize = @sizeOf(win.PROCESSENTRY32);

        if (win.Process32First(snap, &entry) == 0) return false;
        while (true) {
            const name_ptr: [*:0]const u8 = @ptrCast(&entry.szExeFile);
            const name = std.mem.span(name_ptr);
            if (std.ascii.eqlIgnoreCase(name, target_exe)) {
                return true;
            }
            if (win.Process32Next(snap, &entry) == 0) break;
        }
        return false;
    } else {
        const dir = posix.opendir("/proc") orelse return false;
        defer _ = posix.closedir(dir);

        const target_no_exe = if (std.mem.endsWith(u8, target_exe, ".exe"))
            target_exe[0 .. target_exe.len - 4]
        else
            target_exe;

        while (posix.readdir(dir)) |ent| {
            const dname_ptr: [*:0]const u8 = @ptrCast(&ent.d_name);
            const dname = std.mem.span(dname_ptr);
            if (dname.len == 0 or dname[0] < '0' or dname[0] > '9') continue;

            var path_buf: [128]u8 = undefined;
            if (@import("root.zig").bufPrintZ(&path_buf, "/proc/{s}/comm", .{dname})) |comm_path| {
                if (posix.fopen(comm_path.ptr, "rb")) |fp| {
                    defer _ = posix.fclose(fp);
                    var line_buf: [128]u8 = undefined;
                    const n = posix.fread(&line_buf, 1, line_buf.len, fp);
                    if (n > 0) {
                        const comm = std.mem.trim(u8, line_buf[0..n], " \t\r\n");
                        if (std.ascii.eqlIgnoreCase(comm, target_exe) or std.ascii.eqlIgnoreCase(comm, target_no_exe)) {
                            return true;
                        }
                    }
                }
            } else |_| {}

            if (@import("root.zig").bufPrintZ(&path_buf, "/proc/{s}/cmdline", .{dname})) |cmd_path| {
                if (posix.fopen(cmd_path.ptr, "rb")) |fp| {
                    defer _ = posix.fclose(fp);
                    var cmd_buf: [4096]u8 = undefined;
                    const n = posix.fread(&cmd_buf, 1, cmd_buf.len, fp);
                    if (n > 0 and cmdlineMatchesTarget(cmd_buf[0..n], target_exe)) {
                        return true;
                    }
                }
            } else |_| {}
        }
        return false;
    }
}

pub fn eu4Running() bool {
    return processRunning("eu4.exe");
}

test "native process enumeration finds non-existent process as false" {
    try std.testing.expectEqual(false, processRunning("definitely_not_running_eu4_99999.exe"));
}

test "cmdline matching detects native Linux and Proton/Wine EU4 across arbitrary mounts" {
    // Native Linux binary on custom mount
    try std.testing.expect(cmdlineMatchesTarget(
        "/mnt/games/SteamLibrary/steamapps/common/Europa Universalis IV/eu4\x00-skiplauncher\x00",
        "eu4.exe",
    ));
    // Proton / Wine Windows path in argv[0]
    try std.testing.expect(cmdlineMatchesTarget(
        "Z:\\mnt\\games\\SteamLibrary\\steamapps\\common\\Europa Universalis IV\\eu4.exe\x00",
        "eu4.exe",
    ));
    // Proton / Wine single-string argv[0] with flags
    try std.testing.expect(cmdlineMatchesTarget(
        "Z:\\media\\storage\\SteamLibrary\\steamapps\\common\\Europa Universalis IV\\eu4.exe -skiplauncher\x00",
        "eu4.exe",
    ));
    // Wine preloader wrapper
    try std.testing.expect(cmdlineMatchesTarget(
        "/opt/proton/files/bin/wine64-preloader\x00Z:\\run\\media\\games\\Europa Universalis IV\\eu4.exe\x00",
        "eu4.exe",
    ));
    // Python Proton launcher wrapper
    try std.testing.expect(cmdlineMatchesTarget(
        "/usr/bin/python3\x00/mnt/disk2/SteamLibrary/steamapps/common/Proton - Experimental/proton\x00waitforexitandrun\x00/mnt/disk2/SteamLibrary/steamapps/common/Europa Universalis IV/eu4.exe\x00",
        "eu4.exe",
    ));
    // Steam Linux Runtime reaper wrapping native eu4
    try std.testing.expect(cmdlineMatchesTarget(
        "/usr/bin/reaper\x00SteamLaunch\x00AppId=236850\x00--\x00/srv/steam/steamapps/common/Europa Universalis IV/eu4\x00",
        "eu4.exe",
    ));
}

test "cmdline matching avoids false positives on eu4-rpc, steam, shells, and unrelated python" {
    try std.testing.expect(!cmdlineMatchesTarget("/usr/local/bin/eu4-rpc\x00--no-launch\x00", "eu4.exe"));
    try std.testing.expect(!cmdlineMatchesTarget("steam\x00-applaunch\x00236850\x00", "eu4.exe"));
    try std.testing.expect(!cmdlineMatchesTarget("/bin/bash\x00-c\x00echo eu4.exe\x00", "eu4.exe"));
    try std.testing.expect(!cmdlineMatchesTarget("/usr/bin/python3\x00-c\x00print('eu4.exe')\x00", "eu4.exe"));
    try std.testing.expect(!cmdlineMatchesTarget("/opt/tools/my_eu4.exe\x00", "eu4.exe"));
}
