// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");

pub const game_state = @import("game_state.zig");
pub const steam_rp = @import("steam_rp.zig");
pub const process = @import("process.zig");
pub const discord_ipc = @import("discord_ipc.zig");
pub const eu4_files = @import("eu4_files.zig");

pub const VERSION = "0.1.3-unstable";
// Official public Discord detectable-application ID for Europa Universalis IV (not user-specific).
pub const DISCORD_APP_ID = "363409417632481280";
pub const EU4_STEAM_APP_ID = "236850";
pub const LARGE_IMAGE_URL = "https://raw.githubusercontent.com/buntatoes/eu4-rpc/main/assets/icon.png";

pub fn bufPrintZ(buf: []u8, comptime fmt: []const u8, args: anytype) error{NoSpaceLeft}![:0]u8 {
    if (buf.len == 0) return error.NoSpaceLeft;
    const s = std.fmt.bufPrint(buf[0 .. buf.len - 1], fmt, args) catch return error.NoSpaceLeft;
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

test {
    _ = game_state;
    _ = steam_rp;
    _ = process;
    _ = discord_ipc;
    _ = eu4_files;
}
