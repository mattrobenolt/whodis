//! whodis: a prettier whois, backed by RDAP over HTTP.
//!
//! Every query goes to the RDAP bootstrap at rdap.org, which redirects to the
//! authoritative registry's RDAP service. The response is JSON (RFC 9083), so
//! the default view lays out the useful parts, `--short` prints one line, and
//! `--json` hands back the untouched document for another program.

const std = @import("std");
const Io = std.Io;
const mem = std.mem;
const Allocator = mem.Allocator;
const process = std.process;
const build_options = @import("build_options");

const cli = @import("cli");
const http = @import("http");
const stdx = @import("stdx");

const Color = @import("color.zig");
const Fetch = @import("fetch.zig");
const Query = @import("Query.zig");
const Rdap = @import("rdap.zig");
const Render = @import("render.zig");
const stdio = @import("stdio.zig");

const default_server = "https://rdap.org";
const default_timeout_seconds: u32 = 20;
const max_timeout_seconds: u32 = 300;

const Output = enum { pretty, json, short };

const help_text =
    \\whodis: a prettier whois, backed by RDAP over HTTP
    \\
    \\usage: whodis [options] <query>...
    \\
    \\  <query>  A domain name, IP address, AS number, or URL.
    \\           whodis example.com
    \\           whodis 1.1.1.1
    \\           whodis AS13335
    \\           whodis https://example.com/
    \\
    \\options:
    \\  -j, --json             print the raw RDAP JSON response
    \\  -s, --short            print one tab-separated line per query
    \\      --server <url>     RDAP bootstrap base (default: https://rdap.org)
    \\  -t, --timeout <secs>   request timeout in seconds (default: 20)
    \\      --color <when>     colorize output: auto, always, never (default: auto)
    \\      --no-color         same as --color=never
    \\  -h, --help             show this help
    \\  -V, --version          show the version
    \\
;

pub fn main(init: process.Init) !void {
    const arena = init.arena.allocator();
    const code = run(arena, init) catch |err| switch (err) {
        error.OutOfMemory => blk: {
            stdio.err.writeAll("whodis: out of memory\n");
            break :blk @as(u8, 1);
        },
    };
    stdio.exit(code);
}

fn run(arena: Allocator, init: process.Init) error{OutOfMemory}!u8 {
    const io = init.io;
    const env = init.environ_map;

    var args: cli.Args = cli.Args.initAllocator(init.minimal.args, arena) catch |err| {
        stdio.err.print("whodis: cannot read arguments: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer args.deinit();
    const prog = if (args.program_name.len > 0)
        Io.Dir.path.basename(args.program_name)
    else
        "whodis";

    var output: Output = .pretty;
    var color: Color.Choice = .auto;
    var server: []const u8 = default_server;
    var timeout_seconds: u32 = default_timeout_seconds;
    var json_flag = false;
    var short_flag = false;
    var raw_queries: std.ArrayList([]const u8) = .empty;

    while (args.next()) |tok| switch (tok) {
        .positional => |value| try raw_queries.append(arena, value),
        .option => |opt| {
            if (opt.isSwitch("help", 'h')) {
                stdio.out.writeAll(help_text);
                return 0;
            } else if (opt.isSwitch("version", 'V')) {
                stdio.out.print("whodis {s}\n", .{build_options.version});
                return 0;
            } else if (opt.isSwitch("json", 'j')) {
                json_flag = true;
            } else if (opt.isSwitch("short", 's')) {
                short_flag = true;
            } else if (opt.isSwitch("no-color", null)) {
                color = .never;
            } else if (opt.is("color", null)) {
                const raw = args.takeValue(opt) orelse
                    return usageError(prog, "option '{f}' needs a value", .{opt});
                color = Color.Choice.parse(raw) catch
                    return usageError(
                        prog,
                        "invalid color mode '{s}' (use auto, always, or never)",
                        .{raw},
                    );
            } else if (opt.is("server", null)) {
                const raw = args.takeValue(opt) orelse
                    return usageError(prog, "option '{f}' needs a value", .{opt});
                server = normalizeServer(arena, raw) catch
                    return usageError(prog, "invalid server URL '{s}'", .{raw});
            } else if (opt.is("timeout", 't')) {
                const raw = args.takeValue(opt) orelse
                    return usageError(prog, "option '{f}' needs a value", .{opt});
                timeout_seconds = cli.parse(u32, raw) catch
                    return usageError(prog, "invalid timeout '{s}'", .{raw});
                if (timeout_seconds == 0 or timeout_seconds > max_timeout_seconds) {
                    return usageError(
                        prog,
                        "timeout must be between 1 and {d} seconds",
                        .{max_timeout_seconds},
                    );
                }
            } else {
                return usageError(prog, "unknown option '{f}'", .{opt});
            }
        },
    };

    if (json_flag and short_flag) {
        return usageError(prog, "choose one of --json or --short", .{});
    }
    if (json_flag) output = .json;
    if (short_flag) output = .short;
    if (raw_queries.items.len == 0) {
        stdio.err.print("{s}: no query given\n", .{prog});
        stdio.err.print("try '{s} --help' for usage\n", .{prog});
        return 2;
    }

    var queries: std.ArrayList(Query) = .empty;
    for (raw_queries.items) |raw| {
        const query = Query.classify(arena, raw) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidQuery => {
                stdio.err.print("{s}: not a domain, IP address, or AS number: '{s}'\n", .{
                    prog,
                    raw,
                });
                return 2;
            },
        };
        try queries.append(arena, query);
    }

    const tty = Io.File.stdout().isTty(io) catch false;
    const palette: Color.Palette = .{
        .enabled = Color.resolve(
            color,
            tty,
            env.get("NO_COLOR"),
            env.get("CLICOLOR_FORCE"),
            env.get("TERM"),
        ),
    };
    const now_seconds: i64 = @intCast(stdx.time.Timestamp.now(.real).toSeconds());

    var client: Fetch.Client = undefined;
    client.init(init.gpa, io) catch |err| {
        stdio.err.print("{s}: cannot initialize HTTP client: {s}\n", .{ prog, @errorName(err) });
        return 1;
    };
    defer client.deinit();

    var failed = false;
    var printed = false;
    for (queries.items) |query| {
        const path = try query.path(arena);
        const url = try arena.print("{s}/{s}", .{ server, path });
        const response = client.get(arena, url, timeout_seconds) catch |err| {
            reportFetchError(prog, query, err, client.cause(), timeout_seconds);
            failed = true;
            continue;
        };

        if (output == .json) {
            if (response.status == 200) {
                const body = mem.trimEnd(u8, response.body, " \t\r\n");
                if (body.len == 0) {
                    writeQueryPrefix(prog, query);
                    stdio.err.writeAll("empty RDAP response\n");
                    failed = true;
                    continue;
                }
                stdio.out.writeAll(body);
                stdio.out.writeByte('\n');
                printed = true;
            } else {
                try reportHttpError(arena, prog, query, response);
                failed = true;
            }
            continue;
        }

        if (response.status != 200) {
            try reportHttpError(arena, prog, query, response);
            failed = true;
            continue;
        }

        const object = Rdap.parse(arena, response.body) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidJson => {
                writeQueryPrefix(prog, query);
                stdio.err.writeAll("invalid RDAP JSON response\n");
                failed = true;
                continue;
            },
        };

        if (output == .pretty and printed) stdio.out.writeByte('\n');
        switch (output) {
            .pretty => Render.writePretty(arena, stdio.out.writer(), &object, query, .{
                .palette = palette,
                .now_seconds = now_seconds,
            }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.WriteFailed => stdio.exit(0),
            },
            .short => Render.writeShort(arena, stdio.out.writer(), &object, query) catch |err| {
                switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.WriteFailed => stdio.exit(0),
                }
            },
            .json => unreachable,
        }
        printed = true;
    }

    return if (failed) 1 else 0;
}

fn usageError(prog: []const u8, comptime fmt: []const u8, args: anytype) u8 {
    stdio.err.print("{s}: ", .{prog});
    stdio.err.print(fmt ++ "\n", args);
    stdio.err.print("try '{s} --help' for usage\n", .{prog});
    return 2;
}

fn normalizeServer(
    arena: Allocator,
    raw: []const u8,
) error{ InvalidServer, OutOfMemory }![]const u8 {
    const trimmed = mem.trimEnd(u8, raw, "/");
    if (trimmed.len == 0) return error.InvalidServer;
    var url = http.client.Url.parse(arena, trimmed) catch return error.InvalidServer;
    defer url.deinit(arena);
    const value = try arena.dupe(u8, trimmed);
    return value;
}

fn writeQueryPrefix(prog: []const u8, query: Query) void {
    stdio.err.print("{s}: ", .{prog});
    if (query.kind == .autnum) {
        stdio.err.print("AS{s}: ", .{query.value});
    } else {
        stdio.err.print("{s}: ", .{query.value});
    }
}

fn reportFetchError(
    prog: []const u8,
    query: Query,
    err: anyerror,
    cause: ?anyerror,
    timeout_seconds: u32,
) void {
    const chosen = switch (err) {
        error.ReadFailed, error.WriteFailed => cause orelse err,
        else => err,
    };
    writeQueryPrefix(prog, query);
    switch (chosen) {
        error.ResponseTooLarge => stdio.err.print(
            "response exceeded the {d} MiB limit\n",
            .{Fetch.max_body_bytes / (1024 * 1024)},
        ),
        error.TimedOut => stdio.err.print("timed out after {d}s\n", .{timeout_seconds}),
        error.TooManyRedirects => stdio.err.writeAll("too many redirects\n"),
        error.Canceled => stdio.err.writeAll("request canceled\n"),
        error.UnexpectedEof, error.EndOfStream => stdio.err.writeAll(
            "connection closed before a complete response\n",
        ),
        error.ConnectionRefused => stdio.err.writeAll("connection refused\n"),
        error.ReadFailed, error.WriteFailed => stdio.err.writeAll("connection failed\n"),
        else => stdio.err.print("{s}\n", .{@errorName(chosen)}),
    }
}

fn reportHttpError(
    arena: Allocator,
    prog: []const u8,
    query: Query,
    response: Fetch.Response,
) error{OutOfMemory}!void {
    var detail: ?[]const u8 = null;
    if (Rdap.parse(arena, response.body)) |object| {
        detail = try rdapErrorDetail(arena, &object, response.reason);
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidJson => {},
    }

    writeQueryPrefix(prog, query);
    stdio.err.print("HTTP {d}", .{response.status});
    if (response.reason) |reason| stdio.err.print(" {s}", .{reason});
    if (detail) |text| stdio.err.print(": {s}", .{text});
    if (response.retry_after) |after| {
        if (isDigits(after)) {
            stdio.err.print(" (retry after {s}s)", .{after});
        } else {
            stdio.err.print(" (retry after {s})", .{after});
        }
    }
    stdio.err.writeByte('\n');
}

fn rdapErrorDetail(
    arena: Allocator,
    object: *const Rdap.Object,
    reason: ?[]const u8,
) Allocator.Error!?[]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    for (object.description) |raw| {
        const line = mem.trim(u8, raw, " \t\r\n");
        if (line.len > 0) try lines.append(arena, line);
    }
    if (lines.items.len > 0) {
        const joined = try mem.join(arena, " ", lines.items);
        return joined;
    }
    if (object.title) |title| {
        if (reason) |known| {
            if (std.ascii.eqlIgnoreCase(title, known)) return null;
        }
        return title;
    }
    return null;
}

fn isDigits(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) return false;
    }
    return true;
}

test {
    _ = @import("color.zig");
    _ = @import("date.zig");
    _ = @import("Query.zig");
    _ = @import("rdap.zig");
    _ = @import("render.zig");
    _ = @import("vcard.zig");
}

test "normalizeServer trims trailing slashes and rejects other schemes" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings(
        "https://rdap.org",
        try normalizeServer(arena, "https://rdap.org//"),
    );
    try std.testing.expectEqualStrings(
        "http://rdap.org",
        try normalizeServer(arena, "http://rdap.org"),
    );
    try std.testing.expectError(error.InvalidServer, normalizeServer(arena, "ftp://rdap.org"));
    try std.testing.expectError(error.InvalidServer, normalizeServer(arena, "rdap.org"));
}
