//! The two views of an RDAP object: a pretty report and a compact line.
//!
//! The renderers own formatting only. They borrow the parsed object and write
//! to a caller-owned `Io.Writer`; allocation is limited to joining strings the
//! display composes (role lists, vCard display names, CIDR notation) and goes
//! through the caller's arena.

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const mem = std.mem;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const stdx = @import("stdx");
const Term = stdx.term;

const Date = @import("date.zig");
const Query = @import("Query.zig");
const Rdap = @import("rdap.zig");
const Vcard = @import("vcard.zig");

pub const Error = Allocator.Error || Writer.Error;

pub const Options = struct {
    palette: Term.Palette = .init,
    now_seconds: i64,
};

const Table = struct {
    w: *Writer,
    palette: Term.Palette,
    width: usize,

    fn start(self: Table, label: []const u8) Writer.Error!void {
        try self.w.writeAll("  ");
        try self.palette.paint(self.w, .dim, label);
        if (self.width > label.len) {
            try self.w.splatByteAll(' ', self.width - label.len);
        }
        try self.w.writeAll("  ");
    }

    fn cont(self: Table) Writer.Error!void {
        try self.w.splatByteAll(' ', self.width + 4);
    }
};

pub fn writePretty(
    arena: Allocator,
    w: *Writer,
    object: *const Rdap.Object,
    query: Query,
    options: Options,
) Error!void {
    try writeTitle(w, object, query, options);
    try w.writeByte('\n');
    const table: Table = .{
        .w = w,
        .palette = options.palette,
        .width = maxLabelWidth(object, query.kind),
    };
    switch (query.kind) {
        .domain => try writeDomain(arena, table, object, options),
        .ip => try writeNetworkObject(arena, table, object, options),
        .autnum => try writeAutnum(arena, table, object, options),
    }
    if (object.selfLink()) |href| {
        try w.writeByte('\n');
        try w.writeAll("  ");
        try options.palette.paint(w, .dim, "via ");
        try options.palette.paint(w, .dim, href);
        try w.writeByte('\n');
    }
}

fn writeTitle(
    w: *Writer,
    object: *const Rdap.Object,
    query: Query,
    options: Options,
) Writer.Error!void {
    const palette = options.palette;
    try w.writeAll("  ");
    switch (query.kind) {
        .domain => {
            try palette.paint(w, .bold, query.value);
            if (object.unicodeName) |unicode| {
                const ascii = object.ldhName orelse "";
                if (!std.ascii.eqlIgnoreCase(unicode, query.value) and
                    !std.ascii.eqlIgnoreCase(unicode, ascii))
                {
                    try w.writeAll(" (");
                    try w.writeAll(unicode);
                    try w.writeByte(')');
                }
            }
        },
        .ip => {
            try palette.paint(w, .bold, query.value);
        },
        .autnum => {
            try w.print("AS{s}", .{query.value});
        },
    }
    try w.writeAll("  ");
    try palette.paint(w, .dim, query.kind.label());
    try w.writeByte('\n');
}

fn writeDomain(
    arena: Allocator,
    table: Table,
    object: *const Rdap.Object,
    options: Options,
) Error!void {
    try writeEntityTree(arena, table, object.entities);
    try writeEvents(table, object.events, options.now_seconds);
    try writeStatuses(table, object.status);
    if (object.secureDNS) |*secure| try writeDnssec(table, secure);
    try writeNameservers(table, object.nameservers);
    if (object.handle) |handle| try writeSimpleRow(table, "handle", handle);
    try writeRemarks(table, object.remarks);
}

fn writeNetworkObject(
    arena: Allocator,
    table: Table,
    object: *const Rdap.Object,
    options: Options,
) Error!void {
    if (try networkText(arena, object.startAddress, object.endAddress)) |text| {
        try writeSimpleRow(table, "network", text);
    }
    if (object.name) |name| try writeSimpleRow(table, "name", name);
    if (networkHandle(object)) |handle| try writeSimpleRow(table, "handle", handle);
    if (object.type) |kind| try writeSimpleRow(table, "type", kind);
    if (object.country) |country| try writeSimpleRow(table, "country", country);
    try writeStatuses(table, object.status);
    try writeEvents(table, object.events, options.now_seconds);
    try writeEntityTree(arena, table, object.entities);
    try writeRemarks(table, object.remarks);
}

/// APNIC-style handles repeat the address range, which the network row
/// already shows in CIDR form.
fn networkHandle(object: *const Rdap.Object) ?[]const u8 {
    const handle = object.handle orelse return null;
    if (mem.find(u8, handle, " - ") != null) return null;
    return handle;
}

fn writeAutnum(
    arena: Allocator,
    table: Table,
    object: *const Rdap.Object,
    options: Options,
) Error!void {
    if (object.startAutnum) |start| {
        const end = object.endAutnum orelse start;
        if (end != start) {
            const range = try arena.print("AS{d} - AS{d}", .{ start, end });
            try writeSimpleRow(table, "range", range);
        }
    }
    if (object.name) |name| try writeSimpleRow(table, "name", name);
    if (object.handle) |handle| try writeSimpleRow(table, "handle", handle);
    if (object.type) |kind| try writeSimpleRow(table, "type", kind);
    if (object.country) |country| try writeSimpleRow(table, "country", country);
    try writeStatuses(table, object.status);
    try writeEvents(table, object.events, options.now_seconds);
    try writeEntityTree(arena, table, object.entities);
    try writeRemarks(table, object.remarks);
}

fn writeSimpleRow(table: Table, label: []const u8, value: []const u8) Writer.Error!void {
    try table.start(label);
    try table.w.writeAll(value);
    try table.w.writeByte('\n');
}

fn writeStatuses(table: Table, statuses: []const []const u8) Writer.Error!void {
    if (statuses.len == 0) return;
    for (statuses, 0..) |status, index| {
        if (index == 0) try table.start("status") else try table.cont();
        try table.palette.paint(table.w, statusStyle(status), status);
        try table.w.writeByte('\n');
    }
}

const event_order = [_][]const u8{
    "registration",
    "expiration",
    "registrar expiration",
    "transfer",
    "last changed",
};

fn writeEvents(table: Table, events: []const Rdap.Event, now_seconds: i64) Writer.Error!void {
    for (event_order) |wanted| {
        for (events) |event| {
            const action = event.eventAction orelse continue;
            if (!std.ascii.eqlIgnoreCase(action, wanted)) continue;
            try writeEvent(table, event, action, now_seconds);
        }
    }
    for (events) |event| {
        const action = event.eventAction orelse continue;
        if (isOrderedAction(action)) continue;
        try writeEvent(table, event, action, now_seconds);
    }
}

fn isOrderedAction(action: []const u8) bool {
    for (event_order) |known| {
        if (std.ascii.eqlIgnoreCase(action, known)) return true;
    }
    return false;
}

fn writeEvent(
    table: Table,
    event: Rdap.Event,
    action: []const u8,
    now_seconds: i64,
) Writer.Error!void {
    const label = eventLabel(action) orelse return;
    const date_text = event.eventDate orelse return;
    const epoch = Date.parse(date_text) catch {
        try writeSimpleRow(table, label, date_text);
        return;
    };
    try table.start(label);
    if (isExpiration(action)) {
        const style = urgencyStyle(Date.urgency(epoch, now_seconds));
        try table.palette.begin(table.w, style);
        try Date.writeDate(table.w, epoch);
        try table.w.writeAll(" (");
        try Date.writeRelative(table.w, epoch, now_seconds);
        try table.w.writeByte(')');
        try table.palette.end(table.w, style);
    } else {
        try Date.writeDate(table.w, epoch);
        try table.w.writeAll(" (");
        try table.palette.begin(table.w, .dim);
        try Date.writeRelative(table.w, epoch, now_seconds);
        try table.palette.end(table.w, .dim);
        try table.w.writeByte(')');
    }
    try table.w.writeByte('\n');
}

fn writeDnssec(table: Table, secure: *const Rdap.SecureDns) Writer.Error!void {
    const signed = secure.delegationSigned orelse
        (secure.dsData.len > 0 or secure.keyData.len > 0);
    try table.start("dnssec");
    if (signed) {
        try table.palette.paint(table.w, .green, "signed");
    } else {
        try table.palette.paint(table.w, .dim, "unsigned");
    }
    try table.w.writeByte('\n');

    for (secure.dsData) |ds| {
        const has_detail = ds.keyTag != null or ds.algorithm != null or ds.digestType != null;
        if (has_detail) {
            try table.cont();
            var detail: Detail = .{ .w = table.w };
            if (ds.keyTag) |key_tag| try detail.add("key tag {d}", .{key_tag});
            if (ds.algorithm) |algorithm| try detail.add("algorithm {d}", .{algorithm});
            if (ds.digestType) |digest_type| {
                try detail.add("digest type {d}", .{digest_type});
            }
            try table.w.writeByte('\n');
        }
        if (ds.digest) |digest| {
            try table.cont();
            try table.palette.paint(table.w, .dim, "digest ");
            try table.palette.paint(table.w, .dim, digest);
            try table.w.writeByte('\n');
        }
    }
    for (secure.keyData) |key| {
        const has_detail = key.flags != null or key.protocol != null or key.algorithm != null;
        if (has_detail) {
            try table.cont();
            var detail: Detail = .{ .w = table.w };
            if (key.flags) |flags| try detail.add("flags {d}", .{flags});
            if (key.protocol) |protocol| try detail.add("protocol {d}", .{protocol});
            if (key.algorithm) |algorithm| try detail.add("algorithm {d}", .{algorithm});
            try table.w.writeByte('\n');
        }
    }
}

const Detail = struct {
    w: *Writer,
    wrote: bool = false,

    fn add(self: *Detail, comptime fmt: []const u8, args: anytype) Writer.Error!void {
        if (self.wrote) try self.w.writeAll(", ");
        self.wrote = true;
        try self.w.print(fmt, args);
    }
};

fn writeNameservers(table: Table, nameservers: []const Rdap.Nameserver) Writer.Error!void {
    var wrote = false;
    for (nameservers, 0..) |nameserver, index| {
        const name = nameserver.ldhName orelse nameserver.unicodeName orelse continue;
        if (name.len == 0) continue;
        if (hasEarlierNameserver(nameservers[0..index], name)) continue;
        if (wrote) try table.cont() else try table.start("nameservers");
        try table.w.writeAll(name);
        try table.w.writeByte('\n');
        wrote = true;
    }
}

fn hasEarlierNameserver(nameservers: []const Rdap.Nameserver, name: []const u8) bool {
    for (nameservers) |other| {
        const other_name = other.ldhName orelse other.unicodeName orelse continue;
        if (std.ascii.eqlIgnoreCase(other_name, name)) return true;
    }
    return false;
}

fn writeRemarks(table: Table, remarks: []const Rdap.Remark) Writer.Error!void {
    var wrote = false;
    for (remarks) |remark| {
        for (remark.description) |description| {
            var lines = mem.splitScalar(u8, description, '\n');
            while (lines.next()) |raw| {
                const line = mem.trim(u8, raw, " \t\r");
                if (line.len == 0) continue;
                if (wrote) try table.cont() else try table.start("remarks");
                try table.w.writeAll(line);
                try table.w.writeByte('\n');
                wrote = true;
            }
        }
    }
}

fn writeEntityTree(arena: Allocator, table: Table, entities: []const Rdap.Entity) Error!void {
    for (entities) |*entity| try writeEntity(arena, table, entity);
}

fn writeEntity(arena: Allocator, table: Table, entity: *const Rdap.Entity) Error!void {
    const contact = if (entity.vcardArray) |value|
        try Vcard.parse(arena, value)
    else
        Vcard.Contact{};
    const name = try contact.displayName(arena);
    const label = try joinRoles(arena, entity.roles);
    const has_ids = hasPublicIds(entity.publicIds);

    var started = false;
    if (name != null or has_ids) {
        try table.start(label);
        if (name) |text| try table.palette.paint(table.w, .bold, text);
        if (has_ids) {
            if (name != null) try table.w.writeByte(' ');
            try writePublicIds(table.w, table.palette, entity.publicIds);
        }
        try table.w.writeByte('\n');
        started = true;
    }
    _ = try writeContactLines(table, contact, label, started);
    for (entity.entities) |*child| try writeEntity(arena, table, child);
}

fn joinRoles(arena: Allocator, roles: []const []const u8) Allocator.Error![]const u8 {
    if (roles.len == 0) return "contact";
    const joined = try mem.join(arena, ", ", roles);
    return joined;
}

fn hasPublicIds(public_ids: []const Rdap.PublicId) bool {
    for (public_ids) |public_id| {
        if (public_id.identifier != null) return true;
    }
    return false;
}

fn writePublicIds(
    w: *Writer,
    palette: Term.Palette,
    public_ids: []const Rdap.PublicId,
) Writer.Error!void {
    try w.writeByte('(');
    var first = true;
    for (public_ids) |public_id| {
        const value = public_id.identifier orelse continue;
        if (!first) try w.writeAll(", ");
        first = false;
        if (public_id.type) |kind| {
            if (containsIgnoreCase(kind, "iana")) {
                try palette.paint(w, .dim, "IANA ");
            } else {
                try palette.paint(w, .dim, kind);
                try palette.paint(w, .dim, " ");
            }
        }
        try palette.paint(w, .dim, value);
    }
    try w.writeByte(')');
}

fn writeContactLines(
    table: Table,
    contact: Vcard.Contact,
    label: []const u8,
    started_in: bool,
) Writer.Error!bool {
    var started = started_in;
    if (contact.emails.len > 0 or contact.phones.len > 0) {
        if (started) try table.cont() else try table.start(label);
        for (contact.emails, 0..) |email, index| {
            if (index > 0) try table.w.writeAll(", ");
            try table.palette.paint(table.w, .cyan, email);
        }
        if (contact.emails.len > 0 and contact.phones.len > 0) {
            try table.w.writeAll("  ");
        }
        for (contact.phones, 0..) |phone, index| {
            if (index > 0) try table.w.writeAll(", ");
            try table.w.writeAll(phone);
        }
        try table.w.writeByte('\n');
        started = true;
    }
    for (contact.addresses) |address| {
        if (started) try table.cont() else try table.start(label);
        try table.palette.paint(table.w, .dim, address);
        try table.w.writeByte('\n');
        started = true;
    }
    if (contact.urls.len > 0) {
        if (started) try table.cont() else try table.start(label);
        for (contact.urls, 0..) |url, index| {
            if (index > 0) try table.w.writeAll(", ");
            try table.palette.paint(table.w, .cyan, url);
        }
        try table.w.writeByte('\n');
        started = true;
    }
    return started;
}

fn eventLabel(action: []const u8) ?[]const u8 {
    if (std.ascii.eqlIgnoreCase(action, "last update of RDAP database")) return null;
    if (std.ascii.eqlIgnoreCase(action, "registration")) return "registered";
    if (std.ascii.eqlIgnoreCase(action, "expiration")) return "expires";
    if (std.ascii.eqlIgnoreCase(action, "registrar expiration")) return "registrar expires";
    if (std.ascii.eqlIgnoreCase(action, "last changed")) return "updated";
    if (std.ascii.eqlIgnoreCase(action, "transfer")) return "transferred";
    if (std.ascii.eqlIgnoreCase(action, "reregistration")) return "reregistered";
    if (std.ascii.eqlIgnoreCase(action, "reinstantiation")) return "reinstantiated";
    if (action.len == 0) return null;
    return action;
}

fn isExpiration(action: []const u8) bool {
    return std.ascii.eqlIgnoreCase(action, "expiration") or
        std.ascii.eqlIgnoreCase(action, "registrar expiration");
}

fn urgencyStyle(urgency: Date.Urgency) Term.Style {
    return switch (urgency) {
        .expired, .soon => .red,
        .approaching => .yellow,
        .ok => .green,
    };
}

fn statusStyle(status: []const u8) Term.Style {
    if (std.ascii.eqlIgnoreCase(status, "active") or
        std.ascii.eqlIgnoreCase(status, "ok") or
        std.ascii.eqlIgnoreCase(status, "validated"))
    {
        return .green;
    }
    if (containsIgnoreCase(status, "pending delete") or
        containsIgnoreCase(status, "redemption") or
        containsIgnoreCase(status, "hold") or
        std.ascii.eqlIgnoreCase(status, "inactive"))
    {
        return .red;
    }
    if (std.ascii.startsWithIgnoreCase(status, "client ") or
        std.ascii.startsWithIgnoreCase(status, "server ") or
        containsIgnoreCase(status, "prohibited") or containsIgnoreCase(status, "locked"))
    {
        return .yellow;
    }
    return .plain;
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var index: usize = 0;
    while (index + needle.len <= haystack.len) : (index += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[index .. index + needle.len], needle)) return true;
    }
    return false;
}

fn maxLabelWidth(object: *const Rdap.Object, kind: Query.Kind) usize {
    var width: usize = 0;
    updateWidth(&width, "status", object.status.len > 0);
    updateWidth(&width, "remarks", hasRemarkText(object.remarks));

    switch (kind) {
        .domain => {
            updateWidth(&width, "handle", object.handle != null);
            updateWidth(&width, "dnssec", object.secureDNS != null);
            updateWidth(&width, "nameservers", hasNameserver(object.nameservers));
        },
        .ip => {
            const has_network = object.startAddress != null or object.endAddress != null;
            updateWidth(&width, "network", has_network);
            updateWidth(&width, "name", object.name != null);
            updateWidth(&width, "handle", networkHandle(object) != null);
            updateWidth(&width, "type", object.type != null);
            updateWidth(&width, "country", object.country != null);
        },
        .autnum => {
            const start = object.startAutnum orelse 0;
            const end = object.endAutnum orelse start;
            updateWidth(&width, "handle", object.handle != null);
            updateWidth(&width, "range", end != start);
            updateWidth(&width, "name", object.name != null);
            updateWidth(&width, "type", object.type != null);
            updateWidth(&width, "country", object.country != null);
        },
    }

    for (object.events) |event| {
        const action = event.eventAction orelse continue;
        if (event.eventDate == null) continue;
        if (eventLabel(action)) |label| updateWidth(&width, label, true);
    }
    updateEntityWidth(&width, object.entities);
    return width;
}

fn updateWidth(width: *usize, label: []const u8, present: bool) void {
    if (!present) return;
    if (label.len > width.*) width.* = label.len;
}

fn updateEntityWidth(width: *usize, entities: []const Rdap.Entity) void {
    for (entities) |*entity| {
        var label_len: usize = 0;
        if (entity.roles.len == 0) {
            label_len = "contact".len;
        } else {
            for (entity.roles, 0..) |role, index| {
                if (index > 0) label_len += ", ".len;
                label_len += role.len;
            }
        }
        if (label_len > width.*) width.* = label_len;
        updateEntityWidth(width, entity.entities);
    }
}

fn hasNameserver(nameservers: []const Rdap.Nameserver) bool {
    for (nameservers) |nameserver| {
        if (nameserver.ldhName != null or nameserver.unicodeName != null) return true;
    }
    return false;
}

fn hasRemarkText(remarks: []const Rdap.Remark) bool {
    for (remarks) |remark| {
        for (remark.description) |description| {
            if (mem.trim(u8, description, " \t\r\n").len > 0) return true;
        }
    }
    return false;
}

/// Render the start and end addresses as a CIDR when they span one network,
/// and as a plain range otherwise.
fn networkText(
    arena: Allocator,
    start: ?[]const u8,
    end: ?[]const u8,
) Allocator.Error!?[]const u8 {
    const start_text = start orelse return end;
    const end_text = end orelse return start_text;
    if (mem.eql(u8, start_text, end_text)) return start_text;
    if (cidrPrefix(start_text, end_text)) |prefix| {
        const cidr = try arena.print("{s}/{d}", .{ start_text, prefix });
        return cidr;
    }
    const range = try arena.print("{s} - {s}", .{ start_text, end_text });
    return range;
}

fn cidrPrefix(start_text: []const u8, end_text: []const u8) ?u8 {
    const start = Io.net.IpAddress.parse(start_text, 0) catch return null;
    const end = Io.net.IpAddress.parse(end_text, 0) catch return null;
    var start_bytes: [16]u8 = undefined;
    var end_bytes: [16]u8 = undefined;
    const length: usize = switch (start) {
        .ip4 => |ip| blk: {
            const other = switch (end) {
                .ip4 => |value| value,
                else => return null,
            };
            @memcpy(start_bytes[0..4], ip.bytes[0..]);
            @memcpy(end_bytes[0..4], other.bytes[0..]);
            break :blk 4;
        },
        .ip6 => |ip| blk: {
            const other = switch (end) {
                .ip6 => |value| value,
                else => return null,
            };
            @memcpy(start_bytes[0..16], ip.bytes[0..]);
            @memcpy(end_bytes[0..16], other.bytes[0..]);
            break :blk 16;
        },
    };

    var prefix: u16 = 0;
    var diverged = false;
    for (start_bytes[0..length], end_bytes[0..length]) |left, right| {
        var mask: u8 = 0x80;
        while (mask != 0) : (mask >>= 1) {
            if (!diverged and (left & mask) == (right & mask)) {
                prefix += 1;
            } else {
                diverged = true;
            }
        }
    }
    var bit: u16 = 0;
    for (start_bytes[0..length], end_bytes[0..length]) |left, right| {
        var mask: u8 = 0x80;
        while (mask != 0) : (mask >>= 1) {
            if (bit >= prefix) {
                // A network address has zero host bits; its broadcast has one.
                if ((left & mask) != 0 or (right & mask) == 0) return null;
            }
            bit += 1;
        }
    }
    return @intCast(prefix);
}

pub fn writeShort(
    arena: Allocator,
    w: *Writer,
    object: *const Rdap.Object,
    query: Query,
) Error!void {
    switch (query.kind) {
        .domain => try w.writeAll(query.value),
        .ip => try w.writeAll(query.value),
        .autnum => try w.print("AS{s}", .{query.value}),
    }
    switch (query.kind) {
        .domain => try shortDomain(arena, w, object),
        .ip => try shortNetwork(w, object),
        .autnum => try shortAutnum(arena, w, object),
    }
    try w.writeByte('\n');
}

fn shortDomain(arena: Allocator, w: *Writer, object: *const Rdap.Object) Error!void {
    if (try registrarName(arena, object.entities)) |name| {
        try w.print("\tregistrar={s}", .{name});
    }
    for (object.events) |event| {
        const action = event.eventAction orelse continue;
        if (!std.ascii.eqlIgnoreCase(action, "expiration")) continue;
        const date_text = event.eventDate orelse continue;
        const epoch = Date.parse(date_text) catch continue;
        try w.writeAll("\texpires=");
        try Date.writeDate(w, epoch);
        break;
    }
    if (hasNameserver(object.nameservers)) {
        try w.writeAll("\tnameservers=");
        var first = true;
        for (object.nameservers, 0..) |nameserver, index| {
            const name = nameserver.ldhName orelse nameserver.unicodeName orelse continue;
            if (name.len == 0) continue;
            if (hasEarlierNameserver(object.nameservers[0..index], name)) continue;
            if (!first) try w.writeByte(',');
            first = false;
            try w.writeAll(name);
        }
    }
}

fn shortNetwork(w: *Writer, object: *const Rdap.Object) Writer.Error!void {
    if (object.name) |name| try w.print("\tname={s}", .{name});
    if (object.country) |country| try w.print("\tcountry={s}", .{country});
    if (object.handle) |handle| try w.print("\thandle={s}", .{handle});
}

fn shortAutnum(arena: Allocator, w: *Writer, object: *const Rdap.Object) Error!void {
    if (object.startAutnum) |start| {
        const end = object.endAutnum orelse start;
        if (end != start) {
            const range = try arena.print("AS{d}-AS{d}", .{ start, end });
            try w.print("\trange={s}", .{range});
        }
    }
    try shortNetwork(w, object);
}

fn registrarName(arena: Allocator, entities: []const Rdap.Entity) Allocator.Error!?[]const u8 {
    for (entities) |*entity| {
        if (hasRole(entity.roles, "registrar")) {
            const name = try entityName(arena, entity);
            return name;
        }
        if (try registrarName(arena, entity.entities)) |name| return name;
    }
    return null;
}

fn entityName(arena: Allocator, entity: *const Rdap.Entity) Allocator.Error!?[]const u8 {
    if (entity.vcardArray) |value| {
        const contact = try Vcard.parse(arena, value);
        if (try contact.displayName(arena)) |name| return name;
    }
    return entity.handle;
}

fn hasRole(roles: []const []const u8, role: []const u8) bool {
    for (roles) |value| {
        if (std.ascii.eqlIgnoreCase(value, role)) return true;
    }
    return false;
}

test "pretty domain report aligns fields and colorizes expiry" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const object = try Rdap.parse(arena,
        \\{
        \\  "objectClassName": "domain",
        \\  "ldhName": "EXAMPLE.COM",
        \\  "handle": "2336799_DOMAIN_COM-VRSN",
        \\  "status": ["client delete prohibited", "client update prohibited"],
        \\  "events": [
        \\    {"eventAction": "registration", "eventDate": "1995-08-14T04:00:00Z"},
        \\    {"eventAction": "expiration", "eventDate": "2027-08-13T04:00:00Z"},
        \\    {"eventAction": "last changed", "eventDate": "2026-08-14T08:01:43Z"},
        \\    {"eventAction": "last update of RDAP database", "eventDate": "2026-12-24T11:25:24Z"}
        \\  ],
        \\  "secureDNS": {"delegationSigned": true, "dsData": [
        \\    {"keyTag": 2371, "algorithm": 13, "digestType": 2, "digest": "C988EC42"}
        \\  ]},
        \\  "nameservers": [
        \\    {"ldhName": "ELLIOTT.NS.CLOUDFLARE.COM"},
        \\    {"ldhName": "HERA.NS.CLOUDFLARE.COM"}
        \\  ],
        \\  "entities": [{
        \\    "handle": "376",
        \\    "roles": ["registrar"],
        \\    "publicIds": [{"type": "IANA Registrar ID", "identifier": "376"}],
        \\    "vcardArray": ["vcard", [
        \\      ["fn", {}, "text", "RESERVED-Internet Assigned Numbers Authority"]
        \\    ]]
        \\  }],
        \\  "links": [
        \\    {"rel": "self", "href": "https://rdap.verisign.com/com/v1/domain/example.com"}
        \\  ]
        \\}
    );
    const query: Query = .{ .kind = .domain, .value = "example.com" };
    const now = try Date.parse("2026-12-24T12:00:00Z");

    var buffer: Writer.Allocating = .init(arena);
    defer buffer.deinit();
    try writePretty(arena, &buffer.writer, &object, query, .{ .now_seconds = now });
    const expected =
        \\  example.com  domain
        \\
        \\  registrar    RESERVED-Internet Assigned Numbers Authority (IANA 376)
        \\  registered   1995-08-14 (31 years ago)
        \\  expires      2027-08-13 (in 231 days)
        \\  updated      2026-08-14 (4 months ago)
        \\  status       client delete prohibited
        \\               client update prohibited
        \\  dnssec       signed
        \\               key tag 2371, algorithm 13, digest type 2
        \\               digest C988EC42
        \\  nameservers  ELLIOTT.NS.CLOUDFLARE.COM
        \\               HERA.NS.CLOUDFLARE.COM
        \\  handle       2336799_DOMAIN_COM-VRSN
        \\
        \\  via https://rdap.verisign.com/com/v1/domain/example.com
        \\
    ;
    try testing.expectEqualStrings(expected, buffer.written());

    var colored: Writer.Allocating = .init(arena);
    defer colored.deinit();
    try writePretty(arena, &colored.writer, &object, query, .{
        .palette = .{ .enabled = true },
        .now_seconds = now,
    });
    try testing.expect(mem.find(
        u8,
        colored.written(),
        "\x1b[32m2027-08-13 (in 231 days)\x1b[0m",
    ) != null);
    try testing.expect(mem.find(u8, colored.written(), "\x1b[1mexample.com\x1b[0m") != null);
}

test "pretty network report computes a CIDR from the address range" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const object = try Rdap.parse(arena,
        \\{
        \\  "objectClassName": "ip network",
        \\  "handle": "NET-1-1-1-0-1",
        \\  "startAddress": "1.1.1.0",
        \\  "endAddress": "1.1.1.255",
        \\  "name": "APNIC-LABS",
        \\  "country": "AU",
        \\  "status": ["active"],
        \\  "events": [{"eventAction": "registration", "eventDate": "2011-08-10T23:12:35Z"}],
        \\  "entities": [{
        \\    "handle": "AIC3-AP",
        \\    "roles": ["technical", "administrative"],
        \\    "vcardArray": ["vcard", [
        \\      ["fn", {}, "text", "APNICRANDNET Infrastructure Contact"],
        \\      ["email", {}, "text", "research@apnic.net"]
        \\    ]]
        \\  }]
        \\}
    );
    const query: Query = .{ .kind = .ip, .value = "1.1.1.1" };
    const now = try Date.parse("2026-12-24T12:00:00Z");

    var buffer: Writer.Allocating = .init(arena);
    defer buffer.deinit();
    try writePretty(arena, &buffer.writer, &object, query, .{ .now_seconds = now });
    const expected =
        \\  1.1.1.1  ip network
        \\
        \\  network                    1.1.1.0/24
        \\  name                       APNIC-LABS
        \\  handle                     NET-1-1-1-0-1
        \\  country                    AU
        \\  status                     active
        \\  registered                 2011-08-10 (15 years ago)
        \\  technical, administrative  APNICRANDNET Infrastructure Contact
        \\                             research@apnic.net
        \\
    ;
    try testing.expectEqualStrings(expected, buffer.written());
}

test "pretty follows nested entities and skips notices" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const object = try Rdap.parse(arena,
        \\{
        \\  "objectClassName": "domain",
        \\  "ldhName": "GOOGLE.COM",
        \\  "notices": [{"title": "Terms of Service", "description": ["long text"]}],
        \\  "entities": [{
        \\    "roles": ["registrar"],
        \\    "publicIds": [{"type": "IANA Registrar ID", "identifier": "292"}],
        \\    "vcardArray": ["vcard", [["fn", {}, "text", "MarkMonitor Inc."]]],
        \\    "entities": [{
        \\      "roles": ["abuse"],
        \\      "vcardArray": ["vcard", [
        \\        ["fn", {}, "text", ""],
        \\        ["email", {}, "text", "abusecomplaints@markmonitor.com"],
        \\        ["tel", {}, "uri", "tel:+1.2086851750"]
        \\      ]]
        \\    }]
        \\  }]
        \\}
    );
    const query: Query = .{ .kind = .domain, .value = "google.com" };

    var buffer: Writer.Allocating = .init(arena);
    defer buffer.deinit();
    try writePretty(arena, &buffer.writer, &object, query, .{ .now_seconds = 1_800_000_000 });
    const expected =
        \\  google.com  domain
        \\
        \\  registrar  MarkMonitor Inc. (IANA 292)
        \\  abuse      abusecomplaints@markmonitor.com  +1.2086851750
        \\
    ;
    try testing.expectEqualStrings(expected, buffer.written());
}

test "short prints a tab-separated summary" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const object = try Rdap.parse(arena,
        \\{
        \\  "ldhName": "EXAMPLE.COM",
        \\  "events": [{"eventAction": "expiration", "eventDate": "2027-08-13T04:00:00Z"}],
        \\  "nameservers": [{"ldhName": "A.IANA-SERVERS.NET"}, {"ldhName": "B.IANA-SERVERS.NET"}],
        \\  "entities": [{
        \\    "roles": ["registrar"],
        \\    "vcardArray": ["vcard", [["fn", {}, "text", "RESERVED"]]]
        \\  }]
        \\}
    );
    const query: Query = .{ .kind = .domain, .value = "example.com" };
    var buffer: Writer.Allocating = .init(arena);
    defer buffer.deinit();
    try writeShort(arena, &buffer.writer, &object, query);
    const expected = "example.com\tregistrar=RESERVED\texpires=2027-08-13" ++
        "\tnameservers=A.IANA-SERVERS.NET,B.IANA-SERVERS.NET\n";
    try testing.expectEqualStrings(expected, buffer.written());
}

test "events print in a stable order and a range handle is not repeated" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const object = try Rdap.parse(arena,
        \\{
        \\  "objectClassName": "ip network",
        \\  "handle": "1.1.1.0 - 1.1.1.255",
        \\  "startAddress": "1.1.1.0",
        \\  "endAddress": "1.1.1.255",
        \\  "events": [
        \\    {"eventAction": "last changed", "eventDate": "2023-04-26T22:57:58Z"},
        \\    {"eventAction": "registration", "eventDate": "2011-08-10T23:12:35Z"},
        \\    {"eventAction": "last update of RDAP database", "eventDate": "2026-12-24T11:25:24Z"}
        \\  ]
        \\}
    );
    const query: Query = .{ .kind = .ip, .value = "1.1.1.1" };
    const now = try Date.parse("2026-12-24T12:00:00Z");

    var buffer: Writer.Allocating = .init(arena);
    defer buffer.deinit();
    try writePretty(arena, &buffer.writer, &object, query, .{ .now_seconds = now });
    try testing.expectEqualStrings(
        \\  1.1.1.1  ip network
        \\
        \\  network     1.1.1.0/24
        \\  registered  2011-08-10 (15 years ago)
        \\  updated     2023-04-26 (4 years ago)
        \\
    , buffer.written());
}

test "cidrPrefix accepts whole networks and rejects partial pairs" {
    try testing.expectEqual(@as(?u8, 24), cidrPrefix("1.1.1.0", "1.1.1.255"));
    try testing.expectEqual(@as(?u8, 32), cidrPrefix("1.1.1.1", "1.1.1.1"));
    try testing.expectEqual(@as(?u8, 16), cidrPrefix("10.1.0.0", "10.1.255.255"));
    try testing.expectEqual(@as(?u8, 24), cidrPrefix("10.1.0.0", "10.1.0.255"));
    try testing.expectEqual(@as(?u8, null), cidrPrefix("1.1.1.0", "1.1.2.255"));
    try testing.expectEqual(
        @as(?u8, 48),
        cidrPrefix("2001:db8::", "2001:db8:0:ffff:ffff:ffff:ffff:ffff"),
    );
    try testing.expectEqual(@as(?u8, null), cidrPrefix("1.1.1.0", "2001:db8::"));
}
