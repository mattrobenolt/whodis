//! The one way whodis writes to a terminal.
//!
//! `stdx.stdio` owns the buffered process-wide streams. Everything here is
//! infallible: the first failed write latches the stream's failure and later
//! writes drop. Buffered output only lands on flush, so anything that exits
//! goes through `exit`.

const std = @import("std");
const process = std.process;
const builtin = @import("builtin");

const stdx = @import("stdx");

/// The process's stderr.
pub const err = stdx.stdio.err;
/// The process's stdout.
pub const out = stdx.stdio.out;

pub fn flush() void {
    stdx.stdio.flush();
}

/// Ends the process with buffered output already on its way.
pub fn exit(code: u8) noreturn {
    flush();
    process.exit(code);
}

/// Debug logging, compiled out of release builds.
pub fn debug(comptime fmt: []const u8, args: anytype) void {
    if (comptime builtin.mode != .debug) return;
    err.print("whodis: " ++ fmt ++ "\n", args);
}
