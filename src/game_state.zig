// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");

pub const GamePhase = enum {
    not_running,
    loading,
    main_menu,
    lobby,
    in_game,
};

pub fn historicalAgeForYear(year: u32) ?[]const u8 {
    if (year < 1444) return null;
    if (year < 1510) return "Age of Discovery";
    if (year < 1610) return "Age of Reformation";
    if (year < 1710) return "Age of Absolutism";
    return "Age of Revolutions";
}

pub const RichPresenceUpdate = struct {
    phase: ?GamePhase = null,
    country_buf: [128]u8 = undefined,
    country_len: usize = 0,
    ruler_title_buf: [64]u8 = undefined,
    ruler_title_len: usize = 0,
    status_buf: [192]u8 = undefined,
    status_len: usize = 0,
    year: ?u32 = null,
    multiplayer: bool = false,
    observer: bool = false,

    pub fn country(self: *const RichPresenceUpdate) ?[]const u8 {
        if (self.country_len == 0) return null;
        return self.country_buf[0..self.country_len];
    }

    pub fn rulerTitle(self: *const RichPresenceUpdate) ?[]const u8 {
        if (self.ruler_title_len == 0) return null;
        return self.ruler_title_buf[0..self.ruler_title_len];
    }

    pub fn status(self: *const RichPresenceUpdate) ?[]const u8 {
        if (self.status_len == 0) return null;
        return self.status_buf[0..self.status_len];
    }

    pub fn setCountry(self: *RichPresenceUpdate, text: []const u8) void {
        const n = @min(text.len, self.country_buf.len);
        @memcpy(self.country_buf[0..n], text[0..n]);
        self.country_len = n;
    }

    pub fn setRulerTitle(self: *RichPresenceUpdate, text: []const u8) void {
        const n = @min(text.len, self.ruler_title_buf.len);
        @memcpy(self.ruler_title_buf[0..n], text[0..n]);
        self.ruler_title_len = n;
    }

    pub fn setStatus(self: *RichPresenceUpdate, text: []const u8) void {
        const n = @min(text.len, self.status_buf.len);
        @memcpy(self.status_buf[0..n], text[0..n]);
        self.status_len = n;
    }
};

pub const GameState = struct {
    phase: GamePhase = .not_running,
    country_buf: [128]u8 = undefined,
    country_len: usize = 0,
    ruler_title_buf: [64]u8 = undefined,
    ruler_title_len: usize = 0,
    status_buf: [192]u8 = undefined,
    status_len: usize = 0,
    version_buf: [64]u8 = undefined,
    version_len: usize = 0,
    year: ?u32 = null,
    multiplayer: bool = false,
    observer: bool = false,

    pub fn reset(self: *GameState) void {
        self.phase = .not_running;
        self.country_len = 0;
        self.ruler_title_len = 0;
        self.status_len = 0;
        self.year = null;
        self.multiplayer = false;
        self.observer = false;
    }

    pub fn country(self: *const GameState) ?[]const u8 {
        if (self.country_len == 0) return null;
        return self.country_buf[0..self.country_len];
    }

    pub fn rulerTitle(self: *const GameState) ?[]const u8 {
        if (self.ruler_title_len == 0) return null;
        return self.ruler_title_buf[0..self.ruler_title_len];
    }

    pub fn statusText(self: *const GameState) ?[]const u8 {
        if (self.status_len == 0) return null;
        return self.status_buf[0..self.status_len];
    }

    pub fn gameVersion(self: *const GameState) ?[]const u8 {
        if (self.version_len == 0) return null;
        return self.version_buf[0..self.version_len];
    }

    pub fn setCountry(self: *GameState, text: []const u8) void {
        const n = @min(text.len, self.country_buf.len);
        @memcpy(self.country_buf[0..n], text[0..n]);
        self.country_len = n;
    }

    pub fn setRulerTitle(self: *GameState, text: []const u8) void {
        const n = @min(text.len, self.ruler_title_buf.len);
        @memcpy(self.ruler_title_buf[0..n], text[0..n]);
        self.ruler_title_len = n;
    }

    pub fn setStatus(self: *GameState, text: []const u8) void {
        const n = @min(text.len, self.status_buf.len);
        @memcpy(self.status_buf[0..n], text[0..n]);
        self.status_len = n;
    }

    pub fn setVersion(self: *GameState, text: []const u8) void {
        const n = @min(text.len, self.version_buf.len);
        @memcpy(self.version_buf[0..n], text[0..n]);
        self.version_len = n;
    }

    pub fn applySteamUpdate(self: *GameState, upd: *const RichPresenceUpdate) void {
        if (upd.phase) |p| self.phase = p;
        self.multiplayer = upd.multiplayer;
        self.observer = upd.observer;

        if (self.phase == .main_menu or self.phase == .lobby) {
            self.country_len = 0;
            self.ruler_title_len = 0;
            self.status_len = 0;
            self.year = null;
            return;
        }

        if (upd.country()) |c| {
            self.setCountry(c);
        } else if (self.observer) {
            self.country_len = 0;
        }

        if (upd.rulerTitle()) |t| {
            self.setRulerTitle(t);
        } else {
            self.ruler_title_len = 0;
        }

        if (upd.status()) |s| {
            self.setStatus(s);
        } else {
            self.status_len = 0;
        }

        if (upd.year) |y| {
            self.year = y;
        }
    }

    pub fn modeLabel(self: *const GameState) []const u8 {
        if (self.observer) {
            return if (self.multiplayer) "Multiplayer Observer" else "Observer";
        }
        return if (self.multiplayer) "Multiplayer" else "Singleplayer";
    }

    pub fn formatDetails(self: *const GameState, buf: []u8) []const u8 {
        const y = self.year orelse 1444;
        return switch (self.phase) {
            .not_running => std.fmt.bufPrint(buf, "Not Running", .{}) catch "Not Running",
            .loading => std.fmt.bufPrint(buf, "Loading Europa Universalis IV...", .{}) catch "Loading...",
            .main_menu => std.fmt.bufPrint(buf, "Browsing the Main Menu", .{}) catch "Browsing the Main Menu",
            .lobby => if (self.multiplayer)
                std.fmt.bufPrint(buf, "In Multiplayer Lobby", .{}) catch "In Multiplayer Lobby"
            else
                std.fmt.bufPrint(buf, "In Singleplayer Lobby", .{}) catch "In Singleplayer Lobby",
            .in_game => if (self.observer)
                std.fmt.bufPrint(buf, "Observing the World ({d})", .{y}) catch "Observing the World"
            else if (self.country()) |c|
                std.fmt.bufPrint(buf, "Playing as {s} ({d})", .{ c, y }) catch "Playing Europa Universalis IV"
            else
                std.fmt.bufPrint(buf, "In Campaign ({d})", .{y}) catch "In Campaign",
        };
    }

    pub fn formatState(self: *const GameState, buf: []u8) ?[]const u8 {
        return switch (self.phase) {
            .not_running => null,
            .loading, .main_menu => if (self.gameVersion()) |v|
                std.fmt.bufPrint(buf, "v{s}", .{v}) catch null
            else
                null,
            .lobby => if (self.gameVersion()) |v|
                std.fmt.bufPrint(buf, "{s} · v{s}", .{ self.modeLabel(), v }) catch null
            else
                std.fmt.bufPrint(buf, "{s}", .{self.modeLabel()}) catch null,
            .in_game => blk: {
                const age_opt = if (self.year) |y| historicalAgeForYear(y) else null;
                if (self.statusText()) |st| {
                    if (age_opt) |age| {
                        if (self.gameVersion()) |v| {
                            break :blk std.fmt.bufPrint(buf, "{s} · {s} · v{s}", .{ st, age, v }) catch null;
                        }
                        break :blk std.fmt.bufPrint(buf, "{s} · {s}", .{ st, age }) catch null;
                    }
                    if (self.gameVersion()) |v| {
                        break :blk std.fmt.bufPrint(buf, "{s} · v{s}", .{ st, v }) catch null;
                    }
                    break :blk std.fmt.bufPrint(buf, "{s}", .{st}) catch null;
                }
                if (self.rulerTitle()) |title| {
                    if (age_opt) |age| {
                        if (self.gameVersion()) |v| {
                            break :blk std.fmt.bufPrint(buf, "{s} · {s} · v{s}", .{ title, age, v }) catch null;
                        }
                        break :blk std.fmt.bufPrint(buf, "{s} · {s}", .{ title, age }) catch null;
                    }
                }
                if (age_opt) |age| {
                    if (self.gameVersion()) |v| {
                        break :blk std.fmt.bufPrint(buf, "{s} · {s} · v{s}", .{ age, self.modeLabel(), v }) catch null;
                    }
                    break :blk std.fmt.bufPrint(buf, "{s} · {s}", .{ age, self.modeLabel() }) catch null;
                }
                if (self.gameVersion()) |v| {
                    break :blk std.fmt.bufPrint(buf, "{s} · v{s}", .{ self.modeLabel(), v }) catch null;
                }
                break :blk std.fmt.bufPrint(buf, "{s}", .{self.modeLabel()}) catch null;
            },
        };
    }
};

test "historical ages cover 1444 through 1821" {
    try std.testing.expectEqual(@as(?[]const u8, null), historicalAgeForYear(1400));
    try std.testing.expectEqualStrings("Age of Discovery", historicalAgeForYear(1444).?);
    try std.testing.expectEqualStrings("Age of Reformation", historicalAgeForYear(1555).?);
    try std.testing.expectEqualStrings("Age of Absolutism", historicalAgeForYear(1648).?);
    try std.testing.expectEqualStrings("Age of Revolutions", historicalAgeForYear(1789).?);
}

test "game state formats dynamic country swaps and war transitions cleanly" {
    var gs = GameState{};
    gs.setVersion("1.37.5.0");

    var upd1 = RichPresenceUpdate{ .phase = .in_game, .year = 1444 };
    upd1.setCountry("Ottomans");
    upd1.setRulerTitle("Sultan");
    gs.applySteamUpdate(&upd1);

    var d_buf: [256]u8 = undefined;
    var s_buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("Playing as Ottomans (1444)", gs.formatDetails(&d_buf));
    try std.testing.expectEqualStrings("Sultan · Age of Discovery · v1.37.5.0", gs.formatState(&s_buf).?);

    // Mid-game swap to England at war with France in 1453
    var upd2 = RichPresenceUpdate{ .phase = .in_game, .year = 1453 };
    upd2.setCountry("England");
    upd2.setRulerTitle("King");
    upd2.setStatus("At war against France");
    gs.applySteamUpdate(&upd2);

    try std.testing.expectEqualStrings("Playing as England (1453)", gs.formatDetails(&d_buf));
    try std.testing.expectEqualStrings("At war against France · Age of Discovery · v1.37.5.0", gs.formatState(&s_buf).?);

    // Peace returns -> war status clears automatically
    var upd3 = RichPresenceUpdate{ .phase = .in_game, .year = 1520 };
    upd3.setCountry("Great Britain");
    upd3.setRulerTitle("King");
    gs.applySteamUpdate(&upd3);

    try std.testing.expectEqualStrings("Playing as Great Britain (1520)", gs.formatDetails(&d_buf));
    try std.testing.expectEqualStrings("King · Age of Reformation · v1.37.5.0", gs.formatState(&s_buf).?);
}
