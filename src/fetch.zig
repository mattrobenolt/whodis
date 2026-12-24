//! One RDAP lookup over the HTTP client in `baskingspot/http`.
//!
//! The client owns the platform trust store and one kept-alive connection;
//! `get` sends a single GET with the RDAP Accept type, follows the redirect
//! chain that rdap.org answers with, and reads the response into the caller's
//! arena under a hard size cap.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const build_options = @import("build_options");

const http = @import("http");
const stdx = @import("stdx");

/// RDAP documents are small in practice (tens of kilobytes); an 8 MiB cap
/// keeps a hostile or broken registry from growing the arena without bound.
pub const max_body_bytes: usize = 8 * 1024 * 1024;

pub const Response = struct {
    status: u16,
    reason: ?[]const u8,
    body: []const u8,
    retry_after: ?[]const u8 = null,
};

pub const Client = struct {
    inner: http.tls.Client,
    allocator: Allocator,
    io: Io,

    pub fn init(self: *Client, allocator: Allocator, io: Io) !void {
        self.* = .{ .inner = undefined, .allocator = allocator, .io = io };
        try self.inner.init(allocator, io, .{});
    }

    pub fn deinit(self: *Client) void {
        self.inner.deinit();
        self.* = undefined;
    }

    /// The last transport cause, when the failing error was a generic
    /// `ReadFailed` or `WriteFailed` whose real reason the client latched.
    pub fn cause(self: *const Client) ?anyerror {
        return self.inner.readCause() orelse self.inner.writeCause();
    }

    pub fn get(
        self: *Client,
        arena: Allocator,
        url_text: []const u8,
        timeout_seconds: u32,
    ) !Response {
        return self.getAttempt(arena, url_text, timeout_seconds, true);
    }

    fn getAttempt(
        self: *Client,
        arena: Allocator,
        url_text: []const u8,
        timeout_seconds: u32,
        allow_retry: bool,
    ) !Response {
        return self.sendOnce(arena, url_text, timeout_seconds) catch |err| {
            if (allow_retry and self.isClosedConnectionError(err)) {
                try self.reconnect();
                return self.getAttempt(arena, url_text, timeout_seconds, false);
            }
            return err;
        };
    }

    fn sendOnce(
        self: *Client,
        arena: Allocator,
        url_text: []const u8,
        timeout_seconds: u32,
    ) !Response {
        const deadline = try deadlineFromNow(timeout_seconds);
        const user_agent = try arena.print("whodis/{s}", .{build_options.version});
        const headers = [_]http.Header{
            .{ .name = "accept", .value = "application/rdap+json" },
            .{ .name = "user-agent", .value = user_agent },
        };

        var url: http.client.Url = try .parse(self.allocator, url_text);
        defer url.deinit(self.allocator);

        var response = try self.inner.send(url, .{
            .method = .GET,
            .headers = &headers,
            .deadline = deadline,
            .connect_deadline = deadline,
        });
        defer response.body.close();

        const status = response.head.status;
        const retry_after = if (response.head.headers.get("retry-after")) |value|
            try arena.dupe(u8, value)
        else
            null;

        // Some registries close a 404 without framing the body or sending a
        // TLS close_notify, which surfaces as a read error. The status line
        // already arrived, so keep it and report the HTTP error.
        const body: []const u8 = response.readBody(arena, .limited(max_body_bytes)) catch |err|
            switch (err) {
                error.StreamTooLong => return error.ResponseTooLarge,
                error.OutOfMemory => return error.OutOfMemory,
                else => if (status.code() == 200) return err else "",
            };
        return .{
            .status = status.code(),
            .reason = status.phrase(),
            .body = body,
            .retry_after = retry_after,
        };
    }

    /// Verisign, among others, closes an idle connection without a TLS
    /// close_notify. The core client retries a reused connection only on
    /// `EndOfStream`; the TLS reader reports `UnexpectedEof` for that close,
    /// so start over with a fresh connection once.
    fn reconnect(self: *Client) !void {
        self.inner.deinit();
        try self.inner.init(self.allocator, self.io, .{});
    }

    fn isClosedConnectionError(self: *const Client, err: anyerror) bool {
        if (isClosedConnection(err)) return true;
        if (err != error.ReadFailed and err != error.WriteFailed) return false;
        const latched = self.cause() orelse return false;
        return isClosedConnection(latched);
    }
};

fn isClosedConnection(err: anyerror) bool {
    return err == error.UnexpectedEof or
        err == error.EndOfStream or
        err == error.ConnectionResetByPeer;
}

fn deadlineFromNow(timeout_seconds: u32) !stdx.time.OptionalTimestamp {
    const duration = stdx.time.Duration.fromSeconds(timeout_seconds) catch
        return error.InvalidTimeout;
    const now: stdx.time.Timestamp = .now(.awake);
    const deadline = now.add(duration) catch return error.InvalidTimeout;
    return stdx.time.OptionalTimestamp.init(deadline) catch error.InvalidTimeout;
}
