// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
const builtin = @import("builtin");
const gs = @import("game_state.zig");
const proc = @import("process.zig");
const eu4_files = @import("eu4_files.zig");

const win = if (builtin.os.tag == .windows) struct {
    const HMODULE = ?*anyopaque;
    extern "kernel32" fn SetEnvironmentVariableA(lpName: [*:0]const u8, lpValue: [*:0]const u8) callconv(.winapi) i32;
    extern "kernel32" fn SetDllDirectoryW(lpPathName: ?[*:0]const u16) callconv(.winapi) i32;
    extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) HMODULE;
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

fn splitTitleAndCountry(text: []const u8, sep: []const u8, upd: *gs.RichPresenceUpdate) void {
    const trimmed = std.mem.trim(u8, text, " \t,-");
    if (std.mem.indexOf(u8, trimmed, sep)) |idx| {
        const title = std.mem.trim(u8, trimmed[0..idx], " \t");
        const country = std.mem.trim(u8, trimmed[idx + sep.len ..], " \t,-");
        if (country.len > 0) {
            if (title.len > 0) upd.setRulerTitle(title);
            upd.setCountry(country);
            return;
        }
    }
    if (trimmed.len > 0) upd.setCountry(trimmed);
}

fn setWarEnemy(upd: *gs.RichPresenceUpdate, enemy_raw: []const u8) void {
    const enemy = std.mem.trim(u8, enemy_raw, " \t.,-");
    if (enemy.len == 0) return;
    var buf: [192]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "At war against {s}", .{enemy}) catch return;
    upd.setStatus(msg);
}

/// Parses EU4's live Steam Rich Presence text across all 4 official EU4 languages
/// (from EU4's `localisation/richpresence_l_*.yml`):
/// - English:
///   "In the Main Menu"
///   "In the Singleplayer Lobby" / "In the Multiplayer Lobby"
///   "Ruling as $TITLE$ of $COUNTRY$ in $YEAR$"
///   "Leading as $TITLE$ of $COUNTRY$ in war against $ENEMY$ in $YEAR$"
///   "Observing the world in $YEAR$"
/// - French:
///   "Règne en tant que $TITLE$ de $COUNTRY$, année $YEAR$"
///   "En tant que $TITLE$ de $COUNTRY$, mène la guerre contre $ENEMY$ en $YEAR$"
///   "Observe le monde en $YEAR$"
/// - German:
///   "Herrscht als $TITLE$ von $COUNTRY$ im Jahr $YEAR$"
///   "Führt als $TITLE$ von $COUNTRY$ im Jahr $YEAR$ den Krieg gegen $ENEMY$ an"
///   "Beobachtet die Welt im Jahr $YEAR$"
/// - Spanish:
///   "Gobernando como $TITLE$ de $COUNTRY$ en $YEAR$"
///   "Liderando como $TITLE$ de $COUNTRY$ en guerra contra $ENEMY$ en $YEAR$"
///   "Observando el mundo en $YEAR$"
pub fn parseRichPresenceText(raw_text: []const u8) ?gs.RichPresenceUpdate {
    const text = std.mem.trim(u8, raw_text, " \t\r\n");
    if (text.len == 0) return null;

    var upd = gs.RichPresenceUpdate{};
    if (std.mem.indexOf(u8, text, "Multiplayer") != null or
        std.mem.indexOf(u8, text, "multijoueur") != null or
        std.mem.indexOf(u8, text, "Mehrspieler") != null or
        std.mem.indexOf(u8, text, "multijugador") != null)
    {
        upd.multiplayer = true;
    }

    // Main Menu (EN/FR/DE/ES)
    if (std.mem.indexOf(u8, text, "Main Menu") != null or
        std.mem.indexOf(u8, text, "menu principal") != null or
        std.mem.indexOf(u8, text, "Hauptmenü") != null or
        std.mem.indexOf(u8, text, "menú principal") != null or
        std.ascii.eqlIgnoreCase(text, "#main_menu"))
    {
        upd.phase = .main_menu;
        return upd;
    }

    // Lobby (EN/FR/DE/ES)
    if (std.mem.indexOf(u8, text, "Lobby") != null or
        std.mem.indexOf(u8, text, "salon solo") != null or
        std.mem.indexOf(u8, text, "salon multijoueur") != null or
        std.mem.indexOf(u8, text, "sala de jugador") != null or
        std.mem.indexOf(u8, text, "sala de multijugador") != null or
        std.ascii.eqlIgnoreCase(text, "#in_lobby"))
    {
        upd.phase = .lobby;
        return upd;
    }

    // German war template has year in the middle:
    // "Führt als $TITLE$ von $COUNTRY$ im Jahr $YEAR$ den Krieg gegen $ENEMY$ an"
    if (std.mem.startsWith(u8, text, "Führt als ")) {
        const body = text["Führt als ".len..];
        if (std.mem.indexOf(u8, body, " im Jahr ")) |yr_idx| {
            upd.phase = .in_game;
            splitTitleAndCountry(body[0..yr_idx], " von ", &upd);
            const after_yr = body[yr_idx + " im Jahr ".len ..];
            if (after_yr.len >= 4) {
                upd.year = parseYearDigits(after_yr[0..4]);
            }
            if (std.mem.indexOf(u8, after_yr, "Krieg gegen ")) |war_idx| {
                var enemy = after_yr[war_idx + "Krieg gegen ".len ..];
                if (std.mem.endsWith(u8, enemy, " an")) {
                    enemy = enemy[0 .. enemy.len - 3];
                }
                setWarEnemy(&upd, enemy);
            }
            return upd;
        }
    }

    // Strip trailing "(Multiplayer)" if present
    var core = text;
    if (std.mem.indexOf(u8, core, "(Multiplayer)")) |mp_idx| {
        core = std.mem.trim(u8, core[0..mp_idx], " \t");
    }

    // Extract trailing 4-digit year (" in 1444", ", année 1444", " im Jahr 1444", " en 1444", " (1444)", ", 1444")
    if (extractTrailingYear(core)) |res| {
        upd.year = res.year;
        core = res.prefix;
    }

    // Observer mode (EN/FR/DE/ES)
    if (std.mem.indexOf(u8, core, "Observ") != null or
        std.mem.indexOf(u8, core, "Observe ") != null or
        std.mem.indexOf(u8, core, "Beobachtet ") != null)
    {
        upd.phase = .in_game;
        upd.observer = true;
        return upd;
    }

    // English: "Leading as $TITLE$ of $COUNTRY$ in war against $ENEMY$"
    if (std.mem.startsWith(u8, core, "Leading as ")) {
        const body = core["Leading as ".len..];
        upd.phase = .in_game;
        if (std.mem.indexOf(u8, body, " in war against ")) |war_idx| {
            splitTitleAndCountry(body[0..war_idx], " of ", &upd);
            setWarEnemy(&upd, body[war_idx + " in war against ".len ..]);
        } else {
            splitTitleAndCountry(body, " of ", &upd);
        }
        return upd;
    }

    // English: "Ruling as $TITLE$ of $COUNTRY$"
    if (std.mem.startsWith(u8, core, "Ruling as ")) {
        upd.phase = .in_game;
        splitTitleAndCountry(core["Ruling as ".len..], " of ", &upd);
        return upd;
    }

    // French peace: "Règne en tant que $TITLE$ de $COUNTRY$"
    if (std.mem.startsWith(u8, core, "Règne en tant que ")) {
        upd.phase = .in_game;
        splitTitleAndCountry(core["Règne en tant que ".len..], " de ", &upd);
        return upd;
    }

    // French war: "En tant que $TITLE$ de $COUNTRY$, mène la guerre contre $ENEMY$"
    if (std.mem.startsWith(u8, core, "En tant que ")) {
        const body = core["En tant que ".len..];
        upd.phase = .in_game;
        if (std.mem.indexOf(u8, body, ", mène la guerre contre ")) |war_idx| {
            splitTitleAndCountry(body[0..war_idx], " de ", &upd);
            setWarEnemy(&upd, body[war_idx + ", mène la guerre contre ".len ..]);
        } else {
            splitTitleAndCountry(body, " de ", &upd);
        }
        return upd;
    }

    // German peace: "Herrscht als $TITLE$ von $COUNTRY$"
    if (std.mem.startsWith(u8, core, "Herrscht als ")) {
        upd.phase = .in_game;
        splitTitleAndCountry(core["Herrscht als ".len..], " von ", &upd);
        return upd;
    }

    // Spanish peace: "Gobernando como $TITLE$ de $COUNTRY$"
    if (std.mem.startsWith(u8, core, "Gobernando como ")) {
        upd.phase = .in_game;
        splitTitleAndCountry(core["Gobernando como ".len..], " de ", &upd);
        return upd;
    }

    // Spanish war: "Liderando como $TITLE$ de $COUNTRY$ en guerra contra $ENEMY$"
    if (std.mem.startsWith(u8, core, "Liderando como ")) {
        const body = core["Liderando como ".len..];
        upd.phase = .in_game;
        if (std.mem.indexOf(u8, body, " en guerra contra ")) |war_idx| {
            splitTitleAndCountry(body[0..war_idx], " de ", &upd);
            setWarEnemy(&upd, body[war_idx + " en guerra contra ".len ..]);
        } else {
            splitTitleAndCountry(body, " de ", &upd);
        }
        return upd;
    }

    // Generic fallback: "Playing as <COUNTRY>" or "<STATUS> as <COUNTRY>"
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

fn stripYearConnector(prefix: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, prefix, " \t,-:");
    const connectors = [_][]const u8{
        " im Jahr",
        ", année",
        " année",
        " in",
        " en",
    };
    for (connectors) |conn| {
        if (std.mem.endsWith(u8, trimmed, conn)) {
            return std.mem.trim(u8, trimmed[0 .. trimmed.len - conn.len], " \t,-:");
        }
    }
    return trimmed;
}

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
                    .prefix = stripYearConnector(trimmed[0..open_idx]),
                };
            }
        }
    }

    // Case 2: "... in 1444", "... im Jahr 1444", "..., année 1444", "... en 1444", "..., 1444"
    const tail = trimmed[trimmed.len - 4 ..];
    if (parseYearDigits(tail)) |y| {
        const rest = stripYearConnector(trimmed[0 .. trimmed.len - 4]);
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

    /// Passively polls Steam's local IPC rich presence for the local user (AppID 236850).
    /// 100% read-only & VAC-safe: never reads game memory, never injects DLLs, never calls SteamAPI_Init.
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

        var status_buf: [256]u8 = undefined;
        var status_len: usize = 0;
        var display_buf: [256]u8 = undefined;
        var display_len: usize = 0;
        var country_buf: [128]u8 = undefined;
        var country_len: usize = 0;
        var year_buf: [32]u8 = undefined;
        var year_len: usize = 0;
        var fallback_parsed: ?gs.RichPresenceUpdate = null;

        var i: c_int = 0;
        while (i < count) : (i += 1) {
            const kp = key_fn(sf, self.steam_id, i) orelse continue;
            const k = std.mem.span(kp);
            if (k.len == 0) continue;
            const vp = val_fn(sf, self.steam_id, kp) orelse continue;
            const v = std.mem.span(vp);
            if (v.len == 0) continue;

            if (std.ascii.eqlIgnoreCase(k, "status")) {
                const n = @min(v.len, status_buf.len);
                @memcpy(status_buf[0..n], v[0..n]);
                status_len = n;
            } else if (std.ascii.eqlIgnoreCase(k, "steam_display")) {
                const n = @min(v.len, display_buf.len);
                @memcpy(display_buf[0..n], v[0..n]);
                display_len = n;
            } else if (std.ascii.eqlIgnoreCase(k, "country")) {
                const n = @min(v.len, country_buf.len);
                @memcpy(country_buf[0..n], v[0..n]);
                country_len = n;
            } else if (std.ascii.eqlIgnoreCase(k, "year")) {
                const n = @min(v.len, year_buf.len);
                @memcpy(year_buf[0..n], v[0..n]);
                year_len = n;
            } else if (fallback_parsed == null) {
                fallback_parsed = parseRichPresenceText(v);
            }
        }

        if (status_len > 0) {
            if (parseRichPresenceText(status_buf[0..status_len])) |parsed| return parsed;
        }
        if (display_len > 0) {
            if (parseRichPresenceText(display_buf[0..display_len])) |parsed| return parsed;
        }
        if (country_len > 0) {
            var upd = gs.RichPresenceUpdate{ .phase = .in_game };
            upd.setCountry(country_buf[0..country_len]);
            if (year_len > 0) upd.year = parseYearDigits(year_buf[0..year_len]);
            return upd;
        }
        if (fallback_parsed) |fp| return fp;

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
                    var dir_w: [1024]u16 = undefined;
                    if (eu4_files.utf8ToUtf16Z(lib_path[0..sep], &dir_w)) |dw| {
                        _ = win.SetDllDirectoryW(dw.ptr);
                    }
                }
                var lib_w: [1024]u16 = undefined;
                const lw = eu4_files.utf8ToUtf16Z(lib_path, &lib_w) orelse return;
                const h = win.LoadLibraryW(lw.ptr) orelse return;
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

test "parses official EU4 English Rich Presence strings (peace, war, observer, menus)" {
    const p1 = parseRichPresenceText("Ruling as Sultan of Ottomans in 1444").?;
    try std.testing.expectEqual(gs.GamePhase.in_game, p1.phase.?);
    try std.testing.expectEqualStrings("Sultan", p1.rulerTitle().?);
    try std.testing.expectEqualStrings("Ottomans", p1.country().?);
    try std.testing.expectEqual(@as(u32, 1444), p1.year.?);

    const p2 = parseRichPresenceText("Leading as King of England in war against France in 1445").?;
    try std.testing.expectEqual(gs.GamePhase.in_game, p2.phase.?);
    try std.testing.expectEqualStrings("King", p2.rulerTitle().?);
    try std.testing.expectEqualStrings("England", p2.country().?);
    try std.testing.expectEqualStrings("At war against France", p2.status().?);
    try std.testing.expectEqual(@as(u32, 1445), p2.year.?);

    // Country containing "of" in its name
    const p3 = parseRichPresenceText("Ruling as Pope of Kingdom of God in 1518").?;
    try std.testing.expectEqualStrings("Pope", p3.rulerTitle().?);
    try std.testing.expectEqualStrings("Kingdom of God", p3.country().?);
    try std.testing.expectEqual(@as(u32, 1518), p3.year.?);

    const p4 = parseRichPresenceText("Observing the world in 1648").?;
    try std.testing.expectEqual(gs.GamePhase.in_game, p4.phase.?);
    try std.testing.expectEqual(true, p4.observer);
    try std.testing.expectEqual(@as(u32, 1648), p4.year.?);

    const p5 = parseRichPresenceText("In the Main Menu").?;
    try std.testing.expectEqual(gs.GamePhase.main_menu, p5.phase.?);

    const p6 = parseRichPresenceText("In the Singleplayer Lobby").?;
    try std.testing.expectEqual(gs.GamePhase.lobby, p6.phase.?);
    try std.testing.expectEqual(false, p6.multiplayer);

    const p7 = parseRichPresenceText("In the Multiplayer Lobby").?;
    try std.testing.expectEqual(gs.GamePhase.lobby, p7.phase.?);
    try std.testing.expectEqual(true, p7.multiplayer);
}

test "parses official EU4 French, German, and Spanish Rich Presence strings" {
    const fr = parseRichPresenceText("Règne en tant que Roi de France, année 1492").?;
    try std.testing.expectEqualStrings("Roi", fr.rulerTitle().?);
    try std.testing.expectEqualStrings("France", fr.country().?);
    try std.testing.expectEqual(@as(u32, 1492), fr.year.?);

    const de = parseRichPresenceText("Führt als König von Preußen im Jahr 1701 den Krieg gegen Österreich an").?;
    try std.testing.expectEqualStrings("König", de.rulerTitle().?);
    try std.testing.expectEqualStrings("Preußen", de.country().?);
    try std.testing.expectEqualStrings("At war against Österreich", de.status().?);
    try std.testing.expectEqual(@as(u32, 1701), de.year.?);

    const es = parseRichPresenceText("Liderando como Rey de Castilla en guerra contra Granada en 1448").?;
    try std.testing.expectEqualStrings("Rey", es.rulerTitle().?);
    try std.testing.expectEqualStrings("Castilla", es.country().?);
    try std.testing.expectEqualStrings("At war against Granada", es.status().?);
    try std.testing.expectEqual(@as(u32, 1448), es.year.?);
}
