// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
const builtin = @import("builtin");
const gs = @import("game_state.zig");
const proc = @import("process.zig");
const eu4_files = @import("eu4_files.zig");

const win = if (builtin.os.tag == .windows) struct {
    const HMODULE = ?*anyopaque;
    extern "kernel32" fn SetEnvironmentVariableA(lpName: [*:0]const u8, lpValue: [*:0]const u8) callconv(.winapi) i32;
    extern "kernel32" fn SetDllDirectoryA(lpPathName: ?[*:0]const u8) callconv(.winapi) i32;
    extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) callconv(.winapi) HMODULE;
    extern "kernel32" fn GetProcAddress(hModule: HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
} else struct {};

const posix = if (builtin.os.tag != .windows) struct {
    const RTLD_NOW: c_int = 2;
    extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
    extern "c" fn dlopen(filename: ?[*:0]const u8, flags: c_int) ?*anyopaque;
    extern "c" fn dlsym(handle: ?*anyopaque, symbol: [*:0]const u8) ?*anyopaque;
} else struct {};

// Verified x64 vtable indices for ISteamClient021 / ISteamUser023 / ISteamFriends017
const VT_CREATE_PIPE = 0;
const VT_RELEASE_PIPE = 1;
const VT_CONNECT_GLOBAL_USER = 2;
const VT_RELEASE_USER = 4;
const VT_GET_STEAM_USER = 5;
const VT_GET_STEAM_FRIENDS = 8;

const VT_USER_GET_STEAM_ID = 2;

const VT_FRIENDS_GET_RP = 45;
const VT_FRIENDS_GET_RP_KEY_COUNT = 46;
const VT_FRIENDS_GET_RP_KEY_AT = 47;
const VT_FRIENDS_REQUEST_RP = 48;

const CreateInterfaceFn = *const fn ([*:0]const u8, *c_int) callconv(.c) ?*anyopaque;
const CreatePipeFn = *const fn (*anyopaque) callconv(.c) i32;
const ReleasePipeFn = *const fn (*anyopaque, i32) callconv(.c) u8;
const ConnectUserFn = *const fn (*anyopaque, i32) callconv(.c) i32;
const ReleaseUserFn = *const fn (*anyopaque, i32, i32) callconv(.c) void;
const GetIfaceFn = *const fn (*anyopaque, i32, i32, [*:0]const u8) callconv(.c) ?*anyopaque;
const GetSteamIdWinFn = *const fn (*anyopaque, *u64) callconv(.c) *u64;
const GetSteamIdSysvFn = *const fn (*anyopaque) callconv(.c) u64;
const GetRpValFn = *const fn (*anyopaque, u64, [*:0]const u8) callconv(.c) ?[*:0]const u8;
const GetRpCountFn = *const fn (*anyopaque, u64) callconv(.c) c_int;
const GetRpKeyFn = *const fn (*anyopaque, u64, c_int) callconv(.c) ?[*:0]const u8;
const RequestRpFn = *const fn (*anyopaque, u64) callconv(.c) void;

fn vtableSlot(obj: *anyopaque, comptime idx: usize, comptime FnType: type) FnType {
    const vtable_ptr: [*]const usize = @as(*const [*]const usize, @ptrCast(@alignCast(obj))).*;
    return @ptrFromInt(vtable_ptr[idx]);
}

/// Parses EU4's live Steam Rich Presence text into structured phase/country/year/status fields.
/// Handles common EU4 Steam Rich Presence formats:
/// - "In Main Menu" / "In Lobby"
/// - "Playing as Ottomans (1444)" / "Playing as Ottomans (1444) (Multiplayer)"
/// - "Playing as France - 1512" / "Playing as France, 1512"
/// - "<STATUS> as <COUNTRY>, <YEAR>"
/// - "Observing (1444)"
pub fn parseRichPresenceText(raw_text: []const u8) ?gs.RichPresenceUpdate {
    const text = std.mem.trim(u8, raw_text, " \t\r\n");
    if (text.len == 0) return null;

    var upd = gs.RichPresenceUpdate{};
    if (std.mem.indexOf(u8, text, "(Multiplayer)") != null or
        std.mem.indexOf(u8, text, "Multiplayer") != null)
    {
        upd.multiplayer = true;
    }

    if (std.ascii.eqlIgnoreCase(text, "In Main Menu") or
        std.ascii.eqlIgnoreCase(text, "#main_menu") or
        std.mem.indexOf(u8, text, "Main Menu") != null)
    {
        upd.phase = .main_menu;
        return upd;
    }

    if (std.ascii.eqlIgnoreCase(text, "In Lobby") or
        std.ascii.eqlIgnoreCase(text, "#in_lobby") or
        std.mem.indexOf(u8, text, "Lobby") != null)
    {
        upd.phase = .lobby;
        return upd;
    }

    // Strip trailing "(Multiplayer)" for clean country/year extraction
    var core = text;
    if (std.mem.indexOf(u8, core, "(Multiplayer)")) |mp_idx| {
        core = std.mem.trim(u8, core[0..mp_idx], " \t");
    }

    // Extract 4-digit year (1444..1999) if present at the end: "(1444)", ", 1444", " - 1444"
    if (extractTrailingYear(core)) |res| {
        upd.year = res.year;
        core = res.prefix;
    }

    // Check observer mode
    if (std.mem.indexOf(u8, core, "Observ") != null) {
        upd.phase = .in_game;
        upd.observer = true;
        return upd;
    }

    // Match "Playing as <COUNTRY>" or "<STATUS> as <COUNTRY>"
    if (std.mem.indexOf(u8, core, " as ")) |as_idx| {
        const left = std.mem.trim(u8, core[0..as_idx], " \t");
        const right = std.mem.trim(u8, core[as_idx + 4 ..], " \t,-");
        if (right.len > 0) {
            upd.phase = .in_game;
            upd.setCountry(right);
            if (!std.ascii.eqlIgnoreCase(left, "Playing") and left.len > 0) {
                upd.setStatus(left);
            }
            return upd;
        }
    }

    // If year was parsed or non-empty text, still treat as active campaign
    if (upd.year != null) {
        upd.phase = .in_game;
        if (core.len > 0) upd.setCountry(core);
        return upd;
    }

    return null;
}

const YearSplit = struct {
    year: u32,
    prefix: []const u8,
};

fn extractTrailingYear(text: []const u8) ?YearSplit {
    const trimmed = std.mem.trim(u8, text, " \t");
    if (trimmed.len < 4) return null;

    // Case 1: "... (1444)"
    if (trimmed[trimmed.len - 1] == ')') {
        if (std.mem.lastIndexOfScalar(u8, trimmed, '(')) |open_idx| {
            const inner = std.mem.trim(u8, trimmed[open_idx + 1 .. trimmed.len - 1], " \t");
            if (parseYearDigits(inner)) |y| {
                return .{
                    .year = y,
                    .prefix = std.mem.trim(u8, trimmed[0..open_idx], " \t,-"),
                };
            }
        }
    }

    // Case 2: "... , 1444" or "... - 1444" or "... 1444"
    const tail = trimmed[trimmed.len - 4 ..];
    if (parseYearDigits(tail)) |y| {
        const rest = std.mem.trim(u8, trimmed[0 .. trimmed.len - 4], " \t,-:");
        return .{ .year = y, .prefix = rest };
    }

    return null;
}

fn parseYearDigits(s: []const u8) ?u32 {
    if (s.len != 4) return null;
    for (s) |ch| {
        if (ch < '0' or ch > '9') return null;
    }
    const y = std.fmt.parseInt(u32, s, 10) catch return null;
    if (y >= 1300 and y <= 2200) return y;
    return null;
}

pub const SteamRichPresence = struct {
    connected: bool = false,
    client_ptr: ?*anyopaque = null,
    pipe: i32 = 0,
    user: i32 = 0,
    steam_friends: ?*anyopaque = null,
    steam_id: u64 = 0,

    pub fn poll(self: *SteamRichPresence) ?gs.RichPresenceUpdate {
        if (!proc.eu4Running()) {
            if (self.connected) self.disconnect();
            return null;
        }

        if (!self.connected) {
            self.connect();
        }
        if (!self.connected) return null;

        const sf = self.steam_friends orelse return null;
        if (self.steam_id == 0) return null;

        const req_fn = vtableSlot(sf, VT_FRIENDS_REQUEST_RP, RequestRpFn);
        const cnt_fn = vtableSlot(sf, VT_FRIENDS_GET_RP_KEY_COUNT, GetRpCountFn);
        const key_fn = vtableSlot(sf, VT_FRIENDS_GET_RP_KEY_AT, GetRpKeyFn);
        const val_fn = vtableSlot(sf, VT_FRIENDS_GET_RP, GetRpValFn);

        req_fn(sf, self.steam_id);
        const count = cnt_fn(sf, self.steam_id);
        if (count <= 0 or count > 64) return null;

        var status_val: ?[]const u8 = null;
        var display_val: ?[]const u8 = null;
        var country_val: ?[]const u8 = null;
        var year_val: ?[]const u8 = null;

        var i: c_int = 0;
        while (i < count) : (i += 1) {
            const kp = key_fn(sf, self.steam_id, i) orelse continue;
            const k = std.mem.span(kp);
            const vp = val_fn(sf, self.steam_id, kp) orelse continue;
            const v = std.mem.span(vp);
            if (v.len == 0) continue;

            if (std.ascii.eqlIgnoreCase(k, "status")) {
                status_val = v;
            } else if (std.ascii.eqlIgnoreCase(k, "steam_display")) {
                display_val = v;
            } else if (std.ascii.eqlIgnoreCase(k, "country")) {
                country_val = v;
            } else if (std.ascii.eqlIgnoreCase(k, "year")) {
                year_val = v;
            }
        }

        if (status_val) |sv| {
            if (parseRichPresenceText(sv)) |parsed| return parsed;
        }
        if (display_val) |dv| {
            if (parseRichPresenceText(dv)) |parsed| return parsed;
        }
        if (country_val) |cv| {
            var upd = gs.RichPresenceUpdate{ .phase = .in_game };
            upd.setCountry(cv);
            if (year_val) |yv| upd.year = parseYearDigits(yv);
            return upd;
        }

        return null;
    }

    pub fn disconnect(self: *SteamRichPresence) void {
        if (self.connected) {
            if (self.client_ptr) |cp| {
                if (self.pipe > 0 and self.user > 0) {
                    const rel_user = vtableSlot(cp, VT_RELEASE_USER, ReleaseUserFn);
                    rel_user(cp, self.pipe, self.user);
                }
                if (self.pipe > 0) {
                    const rel_pipe = vtableSlot(cp, VT_RELEASE_PIPE, ReleasePipeFn);
                    _ = rel_pipe(cp, self.pipe);
                }
            }
        }
        self.connected = false;
        self.client_ptr = null;
        self.pipe = 0;
        self.user = 0;
        self.steam_friends = null;
        self.steam_id = 0;
    }

    fn connect(self: *SteamRichPresence) void {
        if (@sizeOf(usize) != 8) return;

        // Scope passive Steam IPC pipe to EU4 (AppID 236850) without SteamAPI_Init
        if (builtin.os.tag == .windows) {
            _ = win.SetEnvironmentVariableA("SteamAppId", "236850");
            _ = win.SetEnvironmentVariableA("SteamGameId", "236850");
        } else {
            _ = posix.setenv("SteamAppId", "236850", 1);
            _ = posix.setenv("SteamGameId", "236850", 1);
        }

        var path_buf: [512]u8 = undefined;
        const lib_path = eu4_files.findSteamClientLib(&path_buf) orelse return;

        const create_iface: CreateInterfaceFn = blk: {
            if (builtin.os.tag == .windows) {
                if (std.mem.lastIndexOfAny(u8, lib_path, "\\/")) |sep| {
                    var dir_buf: [512]u8 = undefined;
                    @memcpy(dir_buf[0..sep], lib_path[0..sep]);
                    dir_buf[sep] = 0;
                    _ = win.SetDllDirectoryA(@ptrCast(&dir_buf));
                }
                var lib_z: [513]u8 = undefined;
                @memcpy(lib_z[0..lib_path.len], lib_path);
                lib_z[lib_path.len] = 0;
                const h = win.LoadLibraryA(@ptrCast(&lib_z)) orelse return;
                const sym = win.GetProcAddress(h, "CreateInterface") orelse return;
                break :blk @ptrCast(@alignCast(sym));
            } else {
                var lib_z: [513]u8 = undefined;
                @memcpy(lib_z[0..lib_path.len], lib_path);
                lib_z[lib_path.len] = 0;
                const h = posix.dlopen(@ptrCast(&lib_z), posix.RTLD_NOW) orelse return;
                const sym = posix.dlsym(h, "CreateInterface") orelse return;
                break :blk @ptrCast(@alignCast(sym));
            }
        };

        var rc: c_int = 0;
        const cp = create_iface("SteamClient021", &rc) orelse return;

        const create_pipe = vtableSlot(cp, VT_CREATE_PIPE, CreatePipeFn);
        const release_pipe = vtableSlot(cp, VT_RELEASE_PIPE, ReleasePipeFn);
        const connect_user = vtableSlot(cp, VT_CONNECT_GLOBAL_USER, ConnectUserFn);
        const release_user = vtableSlot(cp, VT_RELEASE_USER, ReleaseUserFn);
        const get_user = vtableSlot(cp, VT_GET_STEAM_USER, GetIfaceFn);
        const get_friends = vtableSlot(cp, VT_GET_STEAM_FRIENDS, GetIfaceFn);

        const pipe = create_pipe(cp);
        if (pipe <= 0) return;

        const user = connect_user(cp, pipe);
        if (user <= 0) {
            _ = release_pipe(cp, pipe);
            return;
        }

        const su = get_user(cp, user, pipe, "SteamUser023") orelse {
            release_user(cp, pipe, user);
            _ = release_pipe(cp, pipe);
            return;
        };
        const sf = get_friends(cp, user, pipe, "SteamFriends017") orelse {
            release_user(cp, pipe, user);
            _ = release_pipe(cp, pipe);
            return;
        };

        var sid: u64 = 0;
        if (builtin.os.tag == .windows) {
            const get_sid = vtableSlot(su, VT_USER_GET_STEAM_ID, GetSteamIdWinFn);
            _ = get_sid(su, &sid);
        } else {
            const get_sid = vtableSlot(su, VT_USER_GET_STEAM_ID, GetSteamIdSysvFn);
            sid = get_sid(su);
        }

        if (sid == 0) {
            release_user(cp, pipe, user);
            _ = release_pipe(cp, pipe);
            return;
        }

        self.client_ptr = cp;
        self.pipe = pipe;
        self.user = user;
        self.steam_friends = sf;
        self.steam_id = sid;
        self.connected = true;
    }
};

test "parses EU4 Steam Rich Presence strings dynamically" {
    const p1 = parseRichPresenceText("Playing as Ottomans (1444)").?;
    try std.testing.expectEqual(gs.GamePhase.in_game, p1.phase.?);
    try std.testing.expectEqualStrings("Ottomans", p1.country().?);
    try std.testing.expectEqual(@as(u32, 1444), p1.year.?);
    try std.testing.expectEqual(false, p1.multiplayer);

    const p2 = parseRichPresenceText("At war against France as England, 1453 (Multiplayer)").?;
    try std.testing.expectEqual(gs.GamePhase.in_game, p2.phase.?);
    try std.testing.expectEqualStrings("England", p2.country().?);
    try std.testing.expectEqualStrings("At war against France", p2.status().?);
    try std.testing.expectEqual(@as(u32, 1453), p2.year.?);
    try std.testing.expectEqual(true, p2.multiplayer);

    const p3 = parseRichPresenceText("In Main Menu").?;
    try std.testing.expectEqual(gs.GamePhase.main_menu, p3.phase.?);

    const p4 = parseRichPresenceText("In Lobby").?;
    try std.testing.expectEqual(gs.GamePhase.lobby, p4.phase.?);
}
