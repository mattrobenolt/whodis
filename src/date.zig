//! RFC 3339 timestamps and the date arithmetic the pretty output needs.
//!
//! RDAP event dates arrive as UTC timestamps with an optional fractional part
//! and an optional numeric offset (`2026-08-19T14:34:18-04:00`). The display
//! uses only the UTC calendar day plus a human distance from now, so parsing
//! reduces the timestamp to epoch seconds and formatting walks back with the
//! same civil-date math Zig's stdx uses.

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const testing = std.testing;

pub const Error = error{InvalidDate};

pub const Urgency = enum { expired, soon, approaching, ok };

/// Parse an RFC 3339 timestamp into UTC epoch seconds.
///
/// Accepts a `T`, `t`, or space between date and time, any number of
/// fractional-second digits, and `Z` or `±HH:MM` (or `±HHMM`) offsets.
pub fn parse(text: []const u8) Error!i64 {
    if (text.len < 19) return error.InvalidDate;
    const year = try digits(text[0..4]);
    const month = try digits(text[5..7]);
    const day = try digits(text[8..10]);
    if (text[4] != '-' or text[7] != '-') return error.InvalidDate;
    if (text[10] != 'T' and text[10] != 't' and text[10] != ' ') return error.InvalidDate;
    if (text[13] != ':' or text[16] != ':') return error.InvalidDate;
    const hour = try digits(text[11..13]);
    const minute = try digits(text[14..16]);
    const second = try digits(text[17..19]);
    if (month < 1 or month > 12) return error.InvalidDate;
    if (day < 1 or day > daysInMonth(year, month)) return error.InvalidDate;
    if (hour > 23 or minute > 59 or second > 60) return error.InvalidDate;

    var at: usize = 19;
    if (at < text.len and text[at] == '.') {
        at += 1;
        const start = at;
        while (at < text.len and std.ascii.isDigit(text[at])) at += 1;
        if (at == start) return error.InvalidDate;
    }

    const offset_seconds = try parseOffset(text[at..]);
    const days = daysFromCivil(year, month, day);
    const seconds = days * std.time.s_per_day +
        @as(i64, @intCast(hour)) * 3600 +
        @as(i64, @intCast(minute)) * 60 +
        @as(i64, @intCast(second));
    return seconds - offset_seconds;
}

fn parseOffset(rest: []const u8) Error!i64 {
    if (rest.len == 1 and (rest[0] == 'Z' or rest[0] == 'z')) return 0;
    if (rest.len != 5 and rest.len != 6) return error.InvalidDate;
    const sign: i64 = switch (rest[0]) {
        '+' => 1,
        '-' => -1,
        else => return error.InvalidDate,
    };
    const hours = try digits(rest[1..3]);
    const minutes = if (rest.len == 6) blk: {
        if (rest[3] != ':') return error.InvalidDate;
        break :blk try digits(rest[4..6]);
    } else try digits(rest[3..5]);
    if (hours > 23 or minutes > 59) return error.InvalidDate;
    return sign * (@as(i64, @intCast(hours)) * 3600 + @as(i64, @intCast(minutes)) * 60);
}

fn digits(text: []const u8) Error!u32 {
    var value: u32 = 0;
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) return error.InvalidDate;
        value = value * 10 + (byte - '0');
    }
    return value;
}

fn isLeapYear(year: u32) bool {
    return @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
}

fn daysInMonth(year: u32, month: u32) u32 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (isLeapYear(year)) 29 else 28,
        else => 0,
    };
}

/// Howard Hinnant's days_from_civil: the day count for a proleptic Gregorian
/// date, counted from 1970-01-01.
fn daysFromCivil(year_in: u32, month: u32, day: u32) i64 {
    const y: i64 = @as(i64, year_in) - @intFromBool(month <= 2);
    const m: i64 = @intCast(month);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const shift: i64 = if (m > 2) -3 else 9;
    const doy = @divFloor(153 * (m + shift) + 2, 5) + @as(i64, day) - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146_097 + doe - 719_468;
}

const Civil = struct {
    year: u32,
    month: u32,
    day: u32,
};

fn civilFromDays(days: i64) Civil {
    const z = days + 719_468;
    const era = @divFloor(z, 146_097);
    const doe = z - era * 146_097;
    const yoe = @divFloor(
        doe - @divFloor(doe, 1_460) + @divFloor(doe, 36_524) - @divFloor(doe, 146_096),
        365,
    );
    var year = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const day = doy - @divFloor(153 * mp + 2, 5) + 1;
    const month = mp + (if (mp < 10) @as(i64, 3) else -9);
    year += @intFromBool(month <= 2);
    return .{
        .year = @intCast(year),
        .month = @intCast(month),
        .day = @intCast(day),
    };
}

/// Write the UTC calendar day of `epoch_seconds` as `YYYY-MM-DD`.
pub fn writeDate(w: *Writer, epoch_seconds: i64) Writer.Error!void {
    const days = @divFloor(epoch_seconds, std.time.s_per_day);
    const date = civilFromDays(days);
    try w.print("{d:0>4}-{d:0>2}-{d:0>2}", .{ date.year, date.month, date.day });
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

test "parse accepts leap days and rejects impossible dates" {
    try testing.expect(try parse("2024-02-29T00:00:00Z") > 0);
    try testing.expectError(error.InvalidDate, parse("2025-02-29T00:00:00Z"));
    try testing.expectError(error.InvalidDate, parse("2026-13-01T00:00:00Z"));
    try testing.expectError(error.InvalidDate, parse("2026-01-32T00:00:00Z"));
    try testing.expectError(error.InvalidDate, parse("2026-01-01T24:00:00Z"));
    try testing.expectError(error.InvalidDate, parse("2026-01-01T00:00:00"));
    try testing.expectError(error.InvalidDate, parse("not a date"));
    try testing.expectError(error.InvalidDate, parse(""));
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
