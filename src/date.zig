//! Date parsing and the wording around it.
//!
//! RDAP event dates arrive as RFC 3339 timestamps with an optional fractional
//! part and an optional numeric offset (`2026-08-19T14:34:18-04:00`). `zeit`
//! parses them and converts the UTC calendar day; this module wraps those two
//! operations and adds the human distance and urgency the report displays.

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const testing = std.testing;

const zeit = @import("zeit");

pub const Error = error{InvalidDate};

pub const Urgency = enum { expired, soon, approaching, ok };

/// Parse an RFC 3339 timestamp into UTC epoch seconds.
pub fn parse(text: []const u8) Error!i64 {
    if (std.mem.trim(u8, text, " \t\r\n").len == 0) return error.InvalidDate;
    const instant = zeit.instantFromText(.rfc3339, text, &zeit.utc) catch
        return error.InvalidDate;
    return instant.unixTimestamp();
}

/// Write the UTC calendar day of `epoch_seconds` as `YYYY-MM-DD`.
pub fn writeDate(w: *Writer, epoch_seconds: i64) Writer.Error!void {
    const time = zeit.instant(.{ .unix_timestamp = epoch_seconds }, &zeit.utc).time();
    const year: u32 = @intCast(@max(time.year, 0));
    try w.print("{d:0>4}-{d:0>2}-{d:0>2}", .{ year, @backingInt(time.month), time.day });
}

/// Write the distance from `now_seconds` to `then_seconds` in words:
/// "31 years ago", "in 232 days", "in 4 months".
pub fn writeRelative(w: *Writer, then_seconds: i64, now_seconds: i64) Writer.Error!void {
    const diff = then_seconds - now_seconds;
    const past = diff < 0;
    const abs: u64 = @intCast(@abs(diff));
    if (abs < 60) return w.writeAll("just now");
    if (abs < 3600) return writeUnit(w, abs / 60, "minute", past);
    if (abs < std.time.s_per_day) return writeUnit(w, abs / 3600, "hour", past);

    const days = abs / std.time.s_per_day;
    if (past) {
        if (days < 60) return writeUnit(w, days, "day", past);
        if (days < 365) return writeUnit(w, (days + 15) / 30, "month", past);
        return writeUnit(w, (days + 182) / 365, "year", past);
    }
    if (days < 365) return writeUnit(w, days, "day", past);
    return writeUnit(w, (days + 182) / 365, "year", past);
}

fn writeUnit(w: *Writer, count: u64, unit: []const u8, past: bool) Writer.Error!void {
    const suffix = if (count == 1) "" else "s";
    if (past) return w.print("{d} {s}{s} ago", .{ count, unit, suffix });
    return w.print("in {d} {s}{s}", .{ count, unit, suffix });
}

/// How close an expiration date is, for color selection.
pub fn urgency(then_seconds: i64, now_seconds: i64) Urgency {
    const diff = then_seconds - now_seconds;
    if (diff < 0) return .expired;
    const days = @divFloor(diff, std.time.s_per_day);
    if (days < 30) return .soon;
    if (days < 90) return .approaching;
    return .ok;
}

test "parse reads Z, offsets, and fractional seconds" {
    try testing.expectEqual(@as(i64, 808_372_800), try parse("1995-08-14T04:00:00Z"));
    // 2026-08-19T14:34:18-04:00 is 18:34:18 UTC.
    const utc = try parse("2026-08-19T18:34:18Z");
    try testing.expectEqual(utc, try parse("2026-08-19T14:34:18-04:00"));
    try testing.expectEqual(utc, try parse("2026-08-19T18:34:18.349955Z"));
    try testing.expectEqual(utc, try parse("2026-08-19T20:34:18+02:00"));
    try testing.expectEqual(utc, try parse("2026-08-19T18:34:18.38Z"));
}

test "parse accepts leap days and rejects malformed text" {
    try testing.expect(try parse("2024-02-29T00:00:00Z") > 0);
    try testing.expectError(error.InvalidDate, parse("2026-01-32T00:00:00Z"));
    try testing.expectError(error.InvalidDate, parse("not a date"));
    try testing.expectError(error.InvalidDate, parse(""));
    try testing.expectError(error.InvalidDate, parse("   "));
}

test "writeDate prints the UTC calendar day" {
    var buffer: [32]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try writeDate(&writer, 808_372_800);
    try testing.expectEqualStrings("1995-08-14", writer.buffered());

    var off: Writer = .fixed(&buffer);
    try writeDate(&off, try parse("2026-08-19T23:30:00-04:00"));
    try testing.expectEqualStrings("2026-08-20", off.buffered());
}

test "writeRelative picks the unit that reads well" {
    const now: i64 = 1_800_000_000;
    try expectRelative("in 30 days", now + 30 * std.time.s_per_day, now);
    try expectRelative("in 1 day", now + 1 * std.time.s_per_day, now);
    try expectRelative("3 hours ago", now - 3 * 3600 - 10, now);
    try expectRelative("2 years ago", now - 800 * std.time.s_per_day, now);
    try expectRelative("in 120 days", now + 120 * std.time.s_per_day, now);
    try expectRelative("in 1 year", now + 400 * std.time.s_per_day, now);
    try expectRelative("just now", now - 20, now);
}

fn expectRelative(expected: []const u8, then_seconds: i64, now: i64) !void {
    var buffer: [64]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try writeRelative(&writer, then_seconds, now);
    try testing.expectEqualStrings(expected, writer.buffered());
}

test "urgency starts at the day boundary" {
    const now: i64 = 1_800_000_000;
    try testing.expectEqual(Urgency.expired, urgency(now - 1, now));
    try testing.expectEqual(Urgency.soon, urgency(now + 29 * std.time.s_per_day, now));
    try testing.expectEqual(Urgency.approaching, urgency(now + 30 * std.time.s_per_day, now));
    try testing.expectEqual(Urgency.ok, urgency(now + 90 * std.time.s_per_day, now));
}
