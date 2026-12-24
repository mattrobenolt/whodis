//! The RDAP response model (RFC 9083), with only the fields the display uses.
//!
//! The wire names stay exactly as the RFC spells them, including the camelCase
//! members, so `std.json` maps the document directly into these types. Every
//! field has a default: a server may omit anything optional, and a field with
//! an unexpected type stops the parse rather than being guessed at. Callers
//! print the raw JSON when they need the whole document.

const std = @import("std");
const mem = std.mem;
const Allocator = mem.Allocator;
const testing = std.testing;

pub const Error = error{InvalidJson} || Allocator.Error;

pub const Event = struct {
    eventAction: ?[]const u8 = null,
    eventDate: ?[]const u8 = null,
    eventActor: ?[]const u8 = null,
};

pub const Link = struct {
    value: ?[]const u8 = null,
    rel: ?[]const u8 = null,
    href: ?[]const u8 = null,
    type: ?[]const u8 = null,
    title: ?[]const u8 = null,
};

pub const PublicId = struct {
    type: ?[]const u8 = null,
    identifier: ?[]const u8 = null,
};

pub const Remark = struct {
    title: ?[]const u8 = null,
    description: []const []const u8 = &.{},
};

pub const Notice = struct {
    title: ?[]const u8 = null,
    description: []const []const u8 = &.{},
};

pub const Nameserver = struct {
    objectClassName: ?[]const u8 = null,
    ldhName: ?[]const u8 = null,
    unicodeName: ?[]const u8 = null,
};

pub const DsData = struct {
    keyTag: ?u32 = null,
    algorithm: ?u32 = null,
    digestType: ?u32 = null,
    digest: ?[]const u8 = null,
};

pub const KeyData = struct {
    flags: ?u32 = null,
    protocol: ?u32 = null,
    algorithm: ?u32 = null,
    publicKey: ?[]const u8 = null,
};

pub const SecureDns = struct {
    delegationSigned: ?bool = null,
    dsData: []const DsData = &.{},
    keyData: []const KeyData = &.{},
};

pub const Entity = struct {
    objectClassName: ?[]const u8 = null,
    handle: ?[]const u8 = null,
    roles: []const []const u8 = &.{},
    status: []const []const u8 = &.{},
    publicIds: []const PublicId = &.{},
    vcardArray: ?std.json.Value = null,
    entities: []const Entity = &.{},
    links: []const Link = &.{},
    remarks: []const Remark = &.{},
    events: []const Event = &.{},
};

pub const Object = struct {
    objectClassName: ?[]const u8 = null,
    handle: ?[]const u8 = null,
    lang: ?[]const u8 = null,
    ldhName: ?[]const u8 = null,
    unicodeName: ?[]const u8 = null,
    status: []const []const u8 = &.{},
    events: []const Event = &.{},
    entities: []const Entity = &.{},
    nameservers: []const Nameserver = &.{},
    secureDNS: ?SecureDns = null,
    links: []const Link = &.{},
    remarks: []const Remark = &.{},
    notices: []const Notice = &.{},
    // Network objects (ip).
    startAddress: ?[]const u8 = null,
    endAddress: ?[]const u8 = null,
    ipVersion: ?[]const u8 = null,
    parentHandle: ?[]const u8 = null,
    type: ?[]const u8 = null,
    // Shared by networks and autnums.
    name: ?[]const u8 = null,
    country: ?[]const u8 = null,
    // Autonomous system objects (autnum).
    startAutnum: ?u32 = null,
    endAutnum: ?u32 = null,
    // RDAP error responses.
    errorCode: ?u32 = null,
    title: ?[]const u8 = null,
    description: []const []const u8 = &.{},

    /// The authoritative record URL the responder points at, when it sends
    /// one beside the other links.
    pub fn selfLink(self: *const Object) ?[]const u8 {
        for (self.links) |link| {
            const rel = link.rel orelse continue;
            if (!mem.eql(u8, rel, "self")) continue;
            return link.href;
        }
        return null;
    }
};

pub fn parse(arena: Allocator, body: []const u8) Error!Object {
    return std.json.parseFromSliceLeaky(Object, arena, body, .{
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidJson,
    };
}

test "parse reads a domain response" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const object = try parse(arena,
        \\{
        \\  "objectClassName": "domain",
        \\  "ldhName": "EXAMPLE.COM",
        \\  "status": ["client delete prohibited", "client update prohibited"],
        \\  "events": [
        \\    {"eventAction": "registration", "eventDate": "1995-08-14T04:00:00Z"},
        \\    {"eventAction": "expiration", "eventDate": "2027-08-13T04:00:00Z"}
        \\  ],
        \\  "nameservers": [{"objectClassName": "nameserver", "ldhName": "A.IANA-SERVERS.NET"}],
        \\  "secureDNS": {"delegationSigned": true, "dsData": [
        \\    {"keyTag": 2371, "algorithm": 13, "digestType": 2, "digest": "ABC"}
        \\  ]},
        \\  "entities": [{
        \\    "objectClassName": "entity",
        \\    "handle": "376",
        \\    "roles": ["registrar"],
        \\    "publicIds": [{"type": "IANA Registrar ID", "identifier": "376"}],
        \\    "vcardArray": ["vcard", [["fn", {}, "text", "IANA"]]],
        \\    "entities": [{
        \\      "roles": ["abuse"],
        \\      "vcardArray": ["vcard", [["email",{},"text","abuse@example.net"]]]
        \\    }]
        \\  }],
        \\  "links": [{"rel": "self", "href": "https://rdap.example.com/domain/example.com"}],
        \\  "unknown": {"ignored": true}
        \\}
    );
    try testing.expectEqualStrings("domain", object.objectClassName.?);
    try testing.expectEqualStrings("EXAMPLE.COM", object.ldhName.?);
    try testing.expectEqual(@as(usize, 2), object.status.len);
    try testing.expectEqualStrings("registration", object.events[0].eventAction.?);
    try testing.expectEqual(@as(u32, 2371), object.secureDNS.?.dsData[0].keyTag.?);
    try testing.expectEqualStrings("A.IANA-SERVERS.NET", object.nameservers[0].ldhName.?);
    try testing.expectEqualStrings("registrar", object.entities[0].roles[0]);
    try testing.expectEqualStrings("abuse", object.entities[0].entities[0].roles[0]);
    try testing.expectEqualStrings("IANA Registrar ID", object.entities[0].publicIds[0].type.?);
    try testing.expectEqualStrings(
        "https://rdap.example.com/domain/example.com",
        object.selfLink().?,
    );
}

test "parse reads an autnum response and an error response" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const autnum = try parse(arena,
        \\{"objectClassName": "autnum", "handle": "NET-15169", "startAutnum": 15169,
        \\ "endAutnum": 15169, "name": "GOOGLE", "country": "US", "type": "DIRECT ALLOCATION"}
    );
    try testing.expectEqual(@as(u32, 15169), autnum.startAutnum.?);
    try testing.expectEqualStrings("GOOGLE", autnum.name.?);

    const failure = try parse(arena,
        \\{"errorCode": 404, "title": "Not Found", "description": ["example.dev not found"]}
    );
    try testing.expectEqual(@as(u32, 404), failure.errorCode.?);
    try testing.expectEqualStrings("Not Found", failure.title.?);
    try testing.expectEqualStrings("example.dev not found", failure.description[0]);
}

test "parse rejects a document that does not match the schema" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try testing.expectError(error.InvalidJson, parse(arena, "not json"));
    try testing.expectError(error.InvalidJson, parse(arena, "{\"status\":\"not-an-array\"}"));
}
