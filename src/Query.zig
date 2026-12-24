//! Turn one command-line argument into an RDAP object type and value.
//!
//! A query is one of three things: a domain, an IP address, or an autonomous
//! system number. A URL is accepted as a convenience and reduced to its host.
//! The classifier is intentionally generous about what a domain may contain
//! and strict about the shapes it can tell apart, so a typo fails before a
//! network round trip instead of turning into a puzzling 404.

const std = @import("std");
const mem = std.mem;
const Allocator = mem.Allocator;
const testing = std.testing;

pub const Kind = enum {
    domain,
    ip,
    autnum,

    /// The RDAP path segment for this object type.
    pub fn segment(self: Kind) []const u8 {
        return switch (self) {
            .domain => "domain",
            .ip => "ip",
            .autnum => "autnum",
        };
    }

    /// The human label shown next to the title.
    pub fn label(self: Kind) []const u8 {
        return switch (self) {
            .domain => "domain",
            .ip => "ip network",
            .autnum => "autnum",
        };
    }
};

const Query = @This();

kind: Kind,
value: []const u8,

/// The path below the RDAP base URL, without a leading slash.
pub fn path(self: Query, allocator: Allocator) Allocator.Error![]u8 {
    return allocator.print("{s}/{s}", .{ self.kind.segment(), self.value });
}

pub const Error = error{InvalidQuery} || Allocator.Error;

pub fn classify(arena: Allocator, raw: []const u8) Error!Query {
    var text = mem.trim(u8, raw, " \t\r\n");
    if (text.len == 0) return error.InvalidQuery;

    if (mem.find(u8, text, "://") != null) {
        text = urlHost(text) orelse return error.InvalidQuery;
    }
    text = mem.trimEnd(u8, text, ".");
    if (text.len == 0) return error.InvalidQuery;

    // An IP literal may be IPv4 or IPv6. `parse` accepts both and rejects
    // zone ids, which do not belong in an RDAP URL.
    if (std.Io.net.IpAddress.parse(text, 0)) |_| {
        return .{ .kind = .ip, .value = try arena.dupe(u8, text) };
    } else |_| {}

    if (parseAutnum(text)) |number| {
        return .{ .kind = .autnum, .value = try arena.print("{d}", .{number}) };
    }

    if (!looksLikeDomain(text)) return error.InvalidQuery;
    const value = try arena.alloc(u8, text.len);
    for (text, 0..) |byte, index| value[index] = std.ascii.toLower(byte);
    return .{ .kind = .domain, .value = value };
}

/// `AS13335`, `as13335`, and `13335` all name the same AS number.
fn parseAutnum(text: []const u8) ?u32 {
    var digits = text;
    if (text.len > 2 and std.ascii.eqlIgnoreCase(text[0..2], "as")) digits = text[2..];
    if (digits.len == 0) return null;
    for (digits) |byte| {
        if (!std.ascii.isDigit(byte)) return null;
    }
    return std.fmt.parseInt(u32, digits, 10) catch null;
}

fn looksLikeDomain(text: []const u8) bool {
    if (text.len < 3 or text[0] == '.' or text[text.len - 1] == '.') return false;
    if (mem.find(u8, text, "..") != null) return false;
    var saw_dot = false;
    for (text) |byte| {
        if (byte == '.') {
            saw_dot = true;
            continue;
        }
        if (std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_') continue;
        if (byte >= 0x80) continue;
        return false;
    }
    return saw_dot;
}

/// The host part of `scheme://[user@]host[:port]/path`, without brackets.
fn urlHost(text: []const u8) ?[]const u8 {
    const scheme_end = mem.find(u8, text, "://") orelse return null;
    const rest = text[scheme_end + 3 ..];
    const authority_end = mem.findAny(u8, rest, "/?#") orelse rest.len;
    var authority = rest[0..authority_end];
    if (mem.findScalar(u8, authority, '@')) |at| authority = authority[at + 1 ..];
    if (authority.len == 0) return null;
    if (authority[0] == '[') {
        const close = mem.findScalar(u8, authority, ']') orelse return null;
        return authority[1..close];
    }
    if (mem.findScalar(u8, authority, ':')) |colon| authority = authority[0..colon];
    return authority;
}

fn expectQuery(arena: Allocator, raw: []const u8, kind: Kind, value: []const u8) !void {
    const query = try classify(arena, raw);
    try testing.expectEqual(kind, query.kind);
    try testing.expectEqualStrings(value, query.value);
}

test "classify recognizes domains, URLs, IPs, and AS numbers" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try expectQuery(arena, "example.com", .domain, "example.com");
    try expectQuery(arena, " EXAMPLE.COM. ", .domain, "example.com");
    try expectQuery(arena, "sub.example.co.uk", .domain, "sub.example.co.uk");
    try expectQuery(arena, "https://user@Example.com:8443/a/b?x=1", .domain, "example.com");
    try expectQuery(arena, "http://example.com", .domain, "example.com");
    try expectQuery(arena, "https://[2001:4860:4860::8888]/status", .ip, "2001:4860:4860::8888");
    try expectQuery(arena, "1.1.1.1", .ip, "1.1.1.1");
    try expectQuery(arena, "2001:4860:4860::8888", .ip, "2001:4860:4860::8888");
    try expectQuery(arena, "AS13335", .autnum, "13335");
    try expectQuery(arena, "as15169", .autnum, "15169");
    try expectQuery(arena, "15169", .autnum, "15169");
    try expectQuery(arena, "AS0", .autnum, "0");
}

test "classify rejects text that is none of the three" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try testing.expectError(error.InvalidQuery, classify(arena, ""));
    try testing.expectError(error.InvalidQuery, classify(arena, "   "));
    try testing.expectError(error.InvalidQuery, classify(arena, "localhost"));
    try testing.expectError(error.InvalidQuery, classify(arena, "not a domain.com"));
    try testing.expectError(error.InvalidQuery, classify(arena, "example.com/path"));
    try testing.expectError(error.InvalidQuery, classify(arena, ".com"));
    try testing.expectError(error.InvalidQuery, classify(arena, "example..com"));
    try testing.expectError(error.InvalidQuery, classify(arena, "99999999999999999999"));
    try testing.expectError(error.InvalidQuery, classify(arena, "https://"));
}

test "path joins the segment and value" {
    const query: Query = .{ .kind = .domain, .value = "example.com" };
    const rendered = try query.path(testing.allocator);
    defer testing.allocator.free(rendered);
    try testing.expectEqualStrings("domain/example.com", rendered);
}
