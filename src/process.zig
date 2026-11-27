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
/// Linux:   /proc/<pid>/comm scan.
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
            const comm_path = @import("root.zig").bufPrintZ(&path_buf, "/proc/{s}/comm", .{dname}) catch continue;
            const fp = posix.fopen(comm_path.ptr, "rb") orelse continue;
            defer _ = posix.fclose(fp);

            var line_buf: [128]u8 = undefined;
            const n = posix.fread(&line_buf, 1, line_buf.len, fp);
            if (n == 0) continue;
            const comm = std.mem.trim(u8, line_buf[0..n], " \t\r\n");
            if (std.ascii.eqlIgnoreCase(comm, target_exe) or std.ascii.eqlIgnoreCase(comm, target_no_exe)) {
                return true;
            }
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
