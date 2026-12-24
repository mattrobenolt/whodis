//! ANSI styling for the pretty output.
//!
//! The palette is small on purpose: dim labels and secondary text, bold names,
//! and the three traffic colors for things with a time pressure (expiry,
//! destructive statuses). A `Palette` is a plain value so tests can turn color
//! off without touching the environment.

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;

pub const Choice = enum {
    auto,
    always,
    never,

    pub fn parse(raw: []const u8) error{InvalidValue}!Choice {
        return std.meta.stringToEnum(Choice, raw) orelse error.InvalidValue;
    }
};

pub const Style = enum {
    plain,
    bold,
    dim,
    red,
    green,
    yellow,
    cyan,

    fn escape(self: Style) []const u8 {
        return switch (self) {
            .plain => "",
            .bold => "\x1b[1m",
            .dim => "\x1b[2m",
            .red => "\x1b[31m",
            .green => "\x1b[32m",
            .yellow => "\x1b[33m",
            .cyan => "\x1b[36m",
        };
    }
};

pub const Palette = struct {
    enabled: bool = false,

    pub fn paint(self: Palette, w: *Writer, style: Style, text: []const u8) Writer.Error!void {
        if (!self.enabled or style == .plain) return w.writeAll(text);
        try w.writeAll(style.escape());
        try w.writeAll(text);
        try w.writeAll("\x1b[0m");
    }

    pub fn begin(self: Palette, w: *Writer, style: Style) Writer.Error!void {
        if (!self.enabled or style == .plain) return;
        try w.writeAll(style.escape());
    }

    pub fn end(self: Palette, w: *Writer, style: Style) Writer.Error!void {
        if (!self.enabled or style == .plain) return;
        try w.writeAll("\x1b[0m");
    }
};

/// Decide whether auto mode should emit escape codes.
///
/// `NO_COLOR` wins over a TTY, `CLICOLOR_FORCE` (any value except empty and
/// `0`) turns color on for a pipe, and `TERM=dumb` turns it off. An explicit
/// `--color=always` or `--color=never` bypasses all of this.
pub fn resolve(
    choice: Choice,
    tty: bool,
    no_color: ?[]const u8,
    clicolor_force: ?[]const u8,
    term: ?[]const u8,
) bool {
    return switch (choice) {
        .always => true,
        .never => false,
        .auto => blk: {
            if (no_color) |value| {
                if (value.len > 0) break :blk false;
            }
            if (clicolor_force) |value| {
                if (value.len > 0 and !std.mem.eql(u8, value, "0")) break :blk true;
            }
            if (term) |value| {
                if (std.mem.eql(u8, value, "dumb")) break :blk false;
            }
            break :blk tty;
        },
    };
}

test "auto follows the terminal, NO_COLOR, CLICOLOR_FORCE, and TERM" {
    const testing = std.testing;
    try testing.expect(resolve(.auto, true, null, null, "xterm-256color"));
    try testing.expect(!resolve(.auto, false, null, null, "xterm-256color"));
    try testing.expect(!resolve(.auto, true, "1", null, "xterm-256color"));
    try testing.expect(!resolve(.auto, false, "1", "1", "xterm-256color"));
    try testing.expect(resolve(.auto, false, null, "1", "xterm-256color"));
    try testing.expect(!resolve(.auto, false, null, "0", "xterm-256color"));
    try testing.expect(!resolve(.auto, true, null, null, "dumb"));
}

test "explicit choices ignore the environment" {
    const testing = std.testing;
    try testing.expect(resolve(.always, false, "1", null, "dumb"));
    try testing.expect(!resolve(.never, true, null, "1", "xterm-256color"));
}

test "paint wraps and plain passes through" {
    const testing = std.testing;
    var buffer: [64]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    const palette: Palette = .{ .enabled = true };
    try palette.paint(&w, .red, "x");
    try testing.expectEqualStrings("\x1b[31mx\x1b[0m", w.buffered());

    var plain: Writer = .fixed(&buffer);
    const off: Palette = .{};
    try off.paint(&plain, .red, "x");
    try testing.expectEqualStrings("x", plain.buffered());
}
