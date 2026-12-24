//! The few vCard fields RDAP entity records actually carry.
//!
//! RDAP embeds a jCard (`vcardArray`: `["vcard", [property, ...]]`) where each
//! property is `[name, parameters, type, value]`. The display needs a name,
//! an organization, and the ways to reach it, so this module pulls those out
//! and leaves the rest in the JSON. Values that are missing, empty, or the
//! wrong shape are skipped instead of failing the whole record.

const std = @import("std");
const Value = std.json.Value;
const mem = std.mem;
const Allocator = mem.Allocator;

pub const Contact = struct {
    formatted_name: ?[]const u8 = null,
    org: ?[]const u8 = null,
    kind: ?[]const u8 = null,
    title: ?[]const u8 = null,
    emails: []const []const u8 = &.{},
    phones: []const []const u8 = &.{},
    urls: []const []const u8 = &.{},
    addresses: []const []const u8 = &.{},

    pub fn isEmpty(self: Contact) bool {
        return self.formatted_name == null and self.org == null and self.title == null and
            self.emails.len == 0 and self.phones.len == 0 and self.urls.len == 0 and
            self.addresses.len == 0;
    }

    /// The name to show. `fn` wins; an `org` that adds information follows in
    /// parentheses ("Abuse (Google Inc.)").
    pub fn displayName(self: Contact, arena: Allocator) Allocator.Error!?[]const u8 {
        const name = self.formatted_name;
        const org = self.org;
        if (name) |formatted| {
            if (org) |organization| {
                if (!std.ascii.eqlIgnoreCase(formatted, organization)) {
                    const combined = try arena.print("{s} ({s})", .{ formatted, organization });
                    return combined;
                }
            }
            return formatted;
        }
        return org orelse self.title;
    }
};

pub fn parse(arena: Allocator, value: Value) Allocator.Error!Contact {
    const outer = switch (value) {
        .array => |array| array.items,
        else => return .{},
    };
    if (outer.len < 2) return .{};
    const marker = stringValue(outer[0]) orelse return .{};
    if (!mem.eql(u8, marker, "vcard")) return .{};
    const properties = switch (outer[1]) {
        .array => |array| array.items,
        else => return .{},
    };

    var contact: Contact = .{};
    var emails: std.ArrayList([]const u8) = .empty;
    var phones: std.ArrayList([]const u8) = .empty;
    var urls: std.ArrayList([]const u8) = .empty;
    var addresses: std.ArrayList([]const u8) = .empty;

    for (properties) |property_value| {
        const property = switch (property_value) {
            .array => |array| array.items,
            else => continue,
        };
        if (property.len < 4) continue;
        const name = stringValue(property[0]) orelse continue;
        const params = objectValue(property[1]);
        const value_at = property[3];

        if (mem.eql(u8, name, "fn")) {
            if (trimmedString(value_at)) |text| contact.formatted_name = text;
        } else if (mem.eql(u8, name, "org")) {
            if (trimmedString(value_at)) |text| contact.org = text;
        } else if (mem.eql(u8, name, "kind")) {
            if (trimmedString(value_at)) |text| contact.kind = text;
        } else if (mem.eql(u8, name, "title") or mem.eql(u8, name, "role")) {
            if (contact.title == null) {
                if (trimmedString(value_at)) |text| contact.title = text;
            }
        } else if (mem.eql(u8, name, "email")) {
            if (trimmedString(value_at)) |text| try appendUnique(arena, &emails, text);
        } else if (mem.eql(u8, name, "tel")) {
            if (trimmedString(value_at)) |text| {
                try appendUnique(arena, &phones, stripTelScheme(text));
            }
        } else if (mem.eql(u8, name, "url")) {
            if (trimmedString(value_at)) |text| try appendUnique(arena, &urls, text);
        } else if (mem.eql(u8, name, "adr")) {
            if (try addressText(arena, params, value_at)) |text| {
                try appendUnique(arena, &addresses, text);
            }
        }
    }

    contact.emails = try emails.toOwnedSlice(arena);
    contact.phones = try phones.toOwnedSlice(arena);
    contact.urls = try urls.toOwnedSlice(arena);
    contact.addresses = try addresses.toOwnedSlice(arena);
    return contact;
}

fn stringValue(value: Value) ?[]const u8 {
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

fn trimmedString(value: Value) ?[]const u8 {
    const text = stringValue(value) orelse return null;
    const trimmed = mem.trim(u8, text, " \t\r\n");
    if (trimmed.len == 0) return null;
    return trimmed;
}

fn objectValue(value: Value) ?std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => null,
    };
}

fn stripTelScheme(text: []const u8) []const u8 {
    if (text.len > 4 and std.ascii.eqlIgnoreCase(text[0..4], "tel:")) return text[4..];
    return text;
}

fn addressText(
    arena: Allocator,
    params: ?std.json.ObjectMap,
    value: Value,
) Allocator.Error!?[]const u8 {
    if (params) |object| {
        if (object.get("label")) |label_value| {
            if (trimmedString(label_value)) |label| {
                const joined = try joinLines(arena, label);
                return joined;
            }
        }
    }
    const components = switch (value) {
        .array => |array| array.items,
        else => return null,
    };
    var parts: std.ArrayList([]const u8) = .empty;
    for (components) |component| {
        if (trimmedString(component)) |text| try parts.append(arena, text);
    }
    if (parts.items.len == 0) return null;
    const joined = try mem.join(arena, ", ", parts.items);
    return joined;
}

/// An address label often arrives as one street line per newline. Fold it
/// into a single line so it sits beside the other contact details.
fn joinLines(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var iterator = mem.splitScalar(u8, text, '\n');
    while (iterator.next()) |line| {
        const trimmed = mem.trim(u8, line, " \t\r");
        if (trimmed.len > 0) try parts.append(arena, trimmed);
    }
    if (parts.items.len == 0) return text;
    const joined = try mem.join(arena, ", ", parts.items);
    return joined;
}

fn appendUnique(
    arena: Allocator,
    list: *std.ArrayList([]const u8),
    text: []const u8,
) Allocator.Error!void {
    for (list.items) |existing| {
        if (mem.eql(u8, existing, text)) return;
    }
    try list.append(arena, text);
}

test "parse reads the common properties and skips empty ones" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const parsed = try std.json.parseFromSliceLeaky(Value, arena,
        \\["vcard",[
        \\  ["version",{},"text","4.0"],
        \\  ["fn",{},"text","Abuse"],
        \\  ["org",{},"text","Google Inc."],
        \\  ["email",{},"text","network-abuse@google.com"],
        \\  ["tel",{"type":"voice"},"uri","tel:+1-650-253-0000"],
        \\  ["url",{},"uri","https://www.google.com"],
        \\  ["adr",{"label":"1 Main St\nTown\nCA\n94043"},"text",["","","","","","",""]],
        \\  ["email",{},"text","network-abuse@google.com"],
        \\  ["tel",{"type":"voice"},"uri",""]
        \\]]
    , .{});
    const contact = try parse(arena, parsed);
    try testing.expectEqualStrings("Abuse", contact.formatted_name.?);
    try testing.expectEqualStrings("Google Inc.", contact.org.?);
    try testing.expectEqual(1, contact.emails.len);
    try testing.expectEqualStrings("network-abuse@google.com", contact.emails[0]);
    try testing.expectEqual(1, contact.phones.len);
    try testing.expectEqualStrings("+1-650-253-0000", contact.phones[0]);
    try testing.expectEqual(1, contact.urls.len);
    try testing.expectEqual(1, contact.addresses.len);
    try testing.expectEqualStrings("1 Main St, Town, CA, 94043", contact.addresses[0]);
    try testing.expectEqualStrings("Abuse (Google Inc.)", (try contact.displayName(arena)).?);
}

test "parse folds address components when no label is present" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const parsed = try std.json.parseFromSliceLeaky(Value, arena,
        \\["vcard",[["adr",{},"text",["","1 Main St","Town","CA","94105","USA"]]]]
    , .{});
    const contact = try parse(arena, parsed);
    try testing.expectEqual(1, contact.addresses.len);
    try testing.expectEqualStrings("1 Main St, Town, CA, 94105, USA", contact.addresses[0]);
}

test "parse tolerates values that are not jCard at all" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try testing.expect((try parse(arena, .{ .string = "nope" })).isEmpty());
    try testing.expect((try parse(arena, .{ .null = {} })).isEmpty());
    try testing.expect((try parse(arena, .{ .array = std.json.Array.init(arena) })).isEmpty());
}
