// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
const builtin = @import("builtin");
const eu4 = @import("eu4_rpc");

extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;
extern "c" fn time(tloc: ?*i64) i64;

const win = if (builtin.os.tag == .windows) struct {
    const HANDLE = ?*anyopaque;
    const ERROR_ALREADY_EXISTS: u32 = 183;
    extern "kernel32" fn Sleep(dwMilliseconds: u32) callconv(.winapi) void;
    extern "kernel32" fn CreateMutexA(
        lpMutexAttributes: ?*anyopaque,
        bInitialOwner: i32,
        lpName: [*:0]const u8,
    ) callconv(.winapi) HANDLE;
    extern "kernel32" fn GetLastError() callconv(.winapi) u32;
    extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) i32;
} else struct {};

const posix = if (builtin.os.tag != .windows) struct {
    const FILE = anyopaque;
    const O_CREAT: c_int = 0o100;
    const O_RDWR: c_int = 2;
    const F_SETLK: c_int = 6;
    const F_WRLCK: i16 = 1;
    const SEEK_SET: i16 = 0;
    const Flock = extern struct {
        l_type: i16,
        l_whence: i16,
        l_start: i64,
        l_len: i64,
        l_pid: i32,
    };
    const SIGINT: c_int = 2;
    const SIGTERM: c_int = 15;
    const SigHandler = *const fn (c_int) callconv(.c) void;
    extern "c" fn signal(sig: c_int, handler: SigHandler) usize;
    extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
    extern "c" fn usleep(usec: u32) c_int;
    extern "c" fn open(pathname: [*:0]const u8, flags: c_int, ...) c_int;
    extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;
    extern "c" fn close(fd: c_int) c_int;
    extern "c" fn mkdir(pathname: [*:0]const u8, mode: u32) c_int;
    extern "c" fn chmod(pathname: [*:0]const u8, mode: u32) c_int;
    extern "c" fn unlink(pathname: [*:0]const u8) c_int;
    extern "c" fn rmdir(pathname: [*:0]const u8) c_int;
    extern "c" fn symlink(target: [*:0]const u8, linkpath: [*:0]const u8) c_int;
    extern "c" fn readlink(pathname: [*:0]const u8, buf: [*]u8, bufsiz: usize) isize;
    extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
    extern "c" fn fread(ptr: [*]u8, size: usize, nmemb: usize, stream: *FILE) usize;
    extern "c" fn fwrite(ptr: [*]const u8, size: usize, nmemb: usize, stream: *FILE) usize;
    extern "c" fn fclose(stream: *FILE) c_int;
} else struct {};

var g_stop = std.atomic.Value(bool).init(false);

fn handleStopSignal(_: c_int) callconv(.c) void {
    g_stop.store(true, .release);
}

fn sleepMs(ms: u32) void {
    if (builtin.os.tag == .windows) {
        win.Sleep(ms);
    } else {
        var remaining: u32 = ms;
        while (remaining > 0 and !g_stop.load(.acquire)) {
            const step: u32 = @min(remaining, 100);
            _ = posix.usleep(step * 1000);
            remaining -= step;
        }
    }
}

fn acquireSingleInstance() bool {
    if (builtin.os.tag == .windows) {
        const mtx = win.CreateMutexA(null, 1, "Local\\Eu4RpcZigSingleInstance");
        if (mtx == null) return false;
        if (win.GetLastError() == win.ERROR_ALREADY_EXISTS) {
            _ = win.CloseHandle(mtx);
            return false;
        }
        return true;
    } else {
        const fd = posix.open("/tmp/eu4-rpc-zig.lock", posix.O_CREAT | posix.O_RDWR, @as(c_uint, 0o600));
        if (fd < 0) return true;
        var fl = std.mem.zeroes(posix.Flock);
        fl.l_type = posix.F_WRLCK;
        fl.l_whence = posix.SEEK_SET;
        if (posix.fcntl(fd, posix.F_SETLK, &fl) < 0) {
            _ = posix.close(fd);
            return false;
        }
        return true;
    }
}

fn mkdirParentsLinux(path: []const u8) void {
    if (builtin.os.tag == .windows) return;
    var buf: [512]u8 = undefined;
    if (path.len >= buf.len) return;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;

    var i: usize = 1;
    while (i < path.len) : (i += 1) {
        if (buf[i] == '/') {
            buf[i] = 0;
            _ = posix.mkdir(@ptrCast(&buf), 0o755);
            buf[i] = '/';
        }
    }
    _ = posix.mkdir(@ptrCast(&buf), 0o755);
}

fn writeFileLinux(path_z: [*:0]const u8, data: []const u8) bool {
    if (builtin.os.tag == .windows) return false;
    const fp = posix.fopen(path_z, "wb") orelse return false;
    defer _ = posix.fclose(fp);
    if (data.len == 0) return true;
    return posix.fwrite(data.ptr, 1, data.len, fp) == data.len;
}

fn copyFileLinux(src_z: [*:0]const u8, dst_z: [*:0]const u8) bool {
    if (builtin.os.tag == .windows) return false;
    const in_fp = posix.fopen(src_z, "rb") orelse return false;
    defer _ = posix.fclose(in_fp);
    const out_fp = posix.fopen(dst_z, "wb") orelse return false;
    defer _ = posix.fclose(out_fp);

    var chunk: [16384]u8 = undefined;
    while (true) {
        const n = posix.fread(&chunk, 1, chunk.len, in_fp);
        if (n == 0) break;
        if (posix.fwrite(&chunk, 1, n, out_fp) != n) return false;
    }
    return true;
}

fn installLinux() void {
    if (builtin.os.tag == .windows) {
        _ = printf("On Windows, run EU4-RPC-Setup-v0.1.2-win64.exe to install.\n");
        return;
    }

    const home_ptr = posix.getenv("HOME") orelse {
        _ = printf("Error: HOME environment variable is not set.\n");
        return;
    };
    const home = std.mem.span(home_ptr);
    const prefix = if (posix.getenv("PREFIX")) |p| std.mem.span(p) else blk: {
        break :blk "";
    };

    var base_buf: [512]u8 = undefined;
    const base_prefix = if (prefix.len > 0)
        prefix
    else
        eu4.bufPrintZ(&base_buf, "{s}/.local", .{home}) catch return;

    var app_dir_buf: [512]u8 = undefined;
    var bin_dir_buf: [512]u8 = undefined;
    var desktop_dir_buf: [512]u8 = undefined;
    var icon_dir_buf: [512]u8 = undefined;

    const app_dir = eu4.bufPrintZ(&app_dir_buf, "{s}/share/eu4-rpc", .{base_prefix}) catch return;
    const bin_dir = eu4.bufPrintZ(&bin_dir_buf, "{s}/bin", .{base_prefix}) catch return;
    const desktop_dir = eu4.bufPrintZ(&desktop_dir_buf, "{s}/share/applications", .{base_prefix}) catch return;
    const icon_dir = eu4.bufPrintZ(&icon_dir_buf, "{s}/share/icons/hicolor/256x256/apps", .{base_prefix}) catch return;

    mkdirParentsLinux(app_dir);
    mkdirParentsLinux(bin_dir);
    mkdirParentsLinux(desktop_dir);
    mkdirParentsLinux(icon_dir);

    var self_buf: [512]u8 = undefined;
    const self_len = posix.readlink("/proc/self/exe", &self_buf, self_buf.len - 1);
    if (self_len <= 0) {
        _ = printf("Error: could not resolve current executable path.\n");
        return;
    }
    self_buf[@intCast(self_len)] = 0;

    var dst_bin_buf: [512]u8 = undefined;
    const dst_bin = eu4.bufPrintZ(&dst_bin_buf, "{s}/eu4-rpc", .{app_dir}) catch return;
    if (!copyFileLinux(@ptrCast(&self_buf), dst_bin.ptr)) {
        _ = printf("Error: failed to copy eu4-rpc binary to %s\n", dst_bin.ptr);
        return;
    }
    _ = posix.chmod(dst_bin.ptr, 0o755);

    var link_buf: [512]u8 = undefined;
    const link_path = eu4.bufPrintZ(&link_buf, "{s}/eu4-rpc", .{bin_dir}) catch return;
    _ = posix.unlink(link_path.ptr);
    _ = posix.symlink(dst_bin.ptr, link_path.ptr);

    const icon_png = @embedFile("icon_png");
    var icon_dst_buf: [512]u8 = undefined;
    const icon_dst = eu4.bufPrintZ(&icon_dst_buf, "{s}/eu4-rpc.png", .{icon_dir}) catch return;
    _ = writeFileLinux(icon_dst.ptr, icon_png);

    var desktop_dst_buf: [512]u8 = undefined;
    const desktop_dst = eu4.bufPrintZ(&desktop_dst_buf, "{s}/eu4-rpc.desktop", .{desktop_dir}) catch return;
    var desktop_content_buf: [1024]u8 = undefined;
    const desktop_content = std.fmt.bufPrint(
        &desktop_content_buf,
        "[Desktop Entry]\n" ++
            "Version=1.0\n" ++
            "Type=Application\n" ++
            "Name=EU4 RPC\n" ++
            "Comment=Discord Rich Presence for Europa Universalis IV\n" ++
            "Exec={s}\n" ++
            "Icon=eu4-rpc\n" ++
            "Terminal=false\n" ++
            "Categories=Game;Utility;\n" ++
            "StartupNotify=false\n",
        .{link_path},
    ) catch return;
    _ = writeFileLinux(desktop_dst.ptr, desktop_content);

    _ = printf("Installed EU4 RPC to %s\nRun with: %s\n", app_dir.ptr, link_path.ptr);
}

fn uninstallLinux() void {
    if (builtin.os.tag == .windows) {
        _ = printf("On Windows, uninstall via Settings -> Apps or EU4-RPC-Setup.exe --uninstall.\n");
        return;
    }
    const home_ptr = posix.getenv("HOME") orelse return;
    const home = std.mem.span(home_ptr);
    var base_buf: [512]u8 = undefined;
    const base_prefix = if (posix.getenv("PREFIX")) |p|
        std.mem.span(p)
    else
        eu4.bufPrintZ(&base_buf, "{s}/.local", .{home}) catch return;

    var p_buf: [512]u8 = undefined;
    if (eu4.bufPrintZ(&p_buf, "{s}/bin/eu4-rpc", .{base_prefix})) |p| _ = posix.unlink(p.ptr) else |_| {}
    if (eu4.bufPrintZ(&p_buf, "{s}/share/applications/eu4-rpc.desktop", .{base_prefix})) |p| _ = posix.unlink(p.ptr) else |_| {}
    if (eu4.bufPrintZ(&p_buf, "{s}/share/icons/hicolor/256x256/apps/eu4-rpc.png", .{base_prefix})) |p| _ = posix.unlink(p.ptr) else |_| {}
    if (eu4.bufPrintZ(&p_buf, "{s}/share/eu4-rpc/eu4-rpc", .{base_prefix})) |p| _ = posix.unlink(p.ptr) else |_| {}
    if (eu4.bufPrintZ(&p_buf, "{s}/share/eu4-rpc", .{base_prefix})) |p| _ = posix.rmdir(p.ptr) else |_| {}
    _ = printf("Uninstalled EU4 RPC.\n");
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var no_launch = false;
    var keep_open = false;
    var run_once = false;

    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-v")) {
            _ = printf("eu4-rpc v%s\n", eu4.VERSION.ptr);
            return;
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            _ = printf(
                "Europa Universalis IV Rich Presence for Discord (Zig Edition v%s, GPL-3.0)\n" ++
                    "Usage: eu4-rpc [OPTIONS]\n\n" ++
                    "Options:\n" ++
                    "  --no-launch    Do not launch EU4 via Steam on startup\n" ++
                    "  --keep-open    Keep running after EU4 closes\n" ++
                    "  --once         Probe EU4 telemetry once, print status, and exit\n" ++
                    "  --install      Install desktop entry & binary to ~/.local (Linux)\n" ++
                    "  --uninstall    Remove installed desktop entry & binary (Linux)\n" ++
                    "  -v, --version  Show version\n" ++
                    "  -h, --help     Show help\n",
                eu4.VERSION.ptr,
            );
            return;
        } else if (std.mem.eql(u8, arg, "--install")) {
            installLinux();
            return;
        } else if (std.mem.eql(u8, arg, "--uninstall")) {
            uninstallLinux();
            return;
        } else if (std.mem.eql(u8, arg, "--no-launch")) {
            no_launch = true;
        } else if (std.mem.eql(u8, arg, "--keep-open")) {
            keep_open = true;
        } else if (std.mem.eql(u8, arg, "--once")) {
            run_once = true;
            no_launch = true;
        }
    }

    if (run_once) {
        var state = eu4.game_state.GameState{};
        var user_dir_buf: [512]u8 = undefined;
        var ver_buf: [64]u8 = undefined;
        if (eu4.eu4_files.findEu4UserDataDir(&user_dir_buf)) |ud| {
            if (eu4.eu4_files.readEu4GameVersion(ud, &ver_buf)) |v| {
                state.setVersion(v);
            }
        }
        var steam_rp = eu4.steam_rp.SteamRichPresence{};
        defer steam_rp.disconnect();
        if (eu4.process.eu4Running()) {
            state.phase = .loading;
            if (steam_rp.poll()) |rp_upd| {
                state.applySteamUpdate(&rp_upd);
            }
        }
        var d_buf: [256]u8 = undefined;
        var s_buf: [256]u8 = undefined;
        const d = state.formatDetails(&d_buf);
        const s = state.formatState(&s_buf) orelse "";
        var d_z: [257]u8 = undefined;
        var s_z: [257]u8 = undefined;
        @memcpy(d_z[0..d.len], d);
        d_z[d.len] = 0;
        @memcpy(s_z[0..s.len], s);
        s_z[s.len] = 0;
        _ = printf("Details: %s\nState:   %s\n", &d_z, &s_z);
        return;
    }

    if (!acquireSingleInstance()) {
        if (!no_launch and !eu4.process.eu4Running()) {
            eu4.eu4_files.launchEu4ViaSteam();
        }
        return;
    }

    if (!no_launch and !eu4.process.eu4Running()) {
        eu4.eu4_files.launchEu4ViaSteam();
    }

    if (builtin.os.tag != .windows) {
        _ = posix.signal(posix.SIGINT, handleStopSignal);
        _ = posix.signal(posix.SIGTERM, handleStopSignal);
    }

    var state = eu4.game_state.GameState{};
    var user_dir_buf: [512]u8 = undefined;
    var user_dir = eu4.eu4_files.findEu4UserDataDir(&user_dir_buf);

    var ver_buf: [64]u8 = undefined;
    if (user_dir) |ud| {
        if (eu4.eu4_files.readEu4GameVersion(ud, &ver_buf)) |v| {
            state.setVersion(v);
        }
    }

    var discord = eu4.discord_ipc.DiscordIpc{};
    defer discord.close();
    var steam_rp = eu4.steam_rp.SteamRichPresence{};
    defer steam_rp.disconnect();

    const session_start: i64 = time(null);
    var game_was_running = false;
    var last_details_buf: [256]u8 = undefined;
    var last_details_len: usize = 0;
    var last_state_buf: [256]u8 = undefined;
    var last_state_len: usize = 0;

    while (!g_stop.load(.acquire)) {
        const running = eu4.process.eu4Running();
        if (running) {
            if (!game_was_running) {
                game_was_running = true;
                if (state.phase == .not_running) {
                    state.phase = .loading;
                }
                user_dir = eu4.eu4_files.findEu4UserDataDir(&user_dir_buf);
                if (user_dir) |ud| {
                    if (eu4.eu4_files.readEu4GameVersion(ud, &ver_buf)) |v| {
                        state.setVersion(v);
                    }
                }
            } else if (state.version_len == 0) {
                if (user_dir == null) {
                    user_dir = eu4.eu4_files.findEu4UserDataDir(&user_dir_buf);
                }
                if (user_dir) |ud| {
                    if (eu4.eu4_files.readEu4GameVersion(ud, &ver_buf)) |v| {
                        state.setVersion(v);
                    }
                }
            }

            if (steam_rp.poll()) |rp_upd| {
                state.applySteamUpdate(&rp_upd);
            }
        } else if (game_was_running) {
            steam_rp.disconnect();
            state.reset();
            discord.clearActivity();
            if (!keep_open) return;
            game_was_running = false;
        }

        if (!discord.connected) {
            _ = discord.connect(eu4.DISCORD_APP_ID);
        }

        if (discord.connected) {
            var d_buf: [256]u8 = undefined;
            var s_buf: [256]u8 = undefined;
            const d = state.formatDetails(&d_buf);
            const s_opt = state.formatState(&s_buf);
            const s_slice = s_opt orelse "";

            const changed = !std.mem.eql(u8, d, last_details_buf[0..last_details_len]) or
                !std.mem.eql(u8, s_slice, last_state_buf[0..last_state_len]);

            if (changed) {
                if (discord.setActivity(
                    d,
                    s_opt,
                    session_start,
                    eu4.LARGE_IMAGE_URL,
                    "Europa Universalis IV",
                )) {
                    @memcpy(last_details_buf[0..d.len], d);
                    last_details_len = d.len;
                    @memcpy(last_state_buf[0..s_slice.len], s_slice);
                    last_state_len = s_slice.len;
                }
            }
        }

        sleepMs(1500);
    }

    if (discord.connected) {
        discord.clearActivity();
    }
}
