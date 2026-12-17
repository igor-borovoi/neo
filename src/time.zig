const std = @import("std");
const builtin = @import("builtin");

pub const is_wasm = builtin.target.cpu.arch.isWasm();

/// On native targets this is `std.Io` from `std.process.Init`. On wasm there is
/// no OS clock; the JS host feeds the current time via `setWasmClock` each
/// frame and `Io` collapses to an empty struct so `Cloud` code stays identical.
pub const Io = if (is_wasm) struct {} else std.Io;

var wasm_clock_ns: i96 = 0;

pub fn setWasmClock(ns: i96) void {
    wasm_clock_ns = ns;
}

/// Thin compat shim wrapping the 0.16 `std.Io` clock API in a
/// `std.time.Instant`-shaped surface (0.15-era API). Keeps source diffs minimal.
pub const Instant = struct {
    nanoseconds: i96 = 0,

    pub fn now(io: Io) Instant {
        if (comptime is_wasm) {
            return .{ .nanoseconds = wasm_clock_ns };
        } else {
            return .{ .nanoseconds = std.Io.Clock.now(.awake, io).nanoseconds };
        }
    }

    pub fn since(self: Instant, earlier: Instant) u64 {
        const diff = self.nanoseconds - earlier.nanoseconds;
        if (diff <= 0) return 0;
        return @intCast(diff);
    }

    pub fn order(self: Instant, other: Instant) std.math.Order {
        return std.math.order(self.nanoseconds, other.nanoseconds);
    }
};

pub fn sleep(io: Io, duration_ns: u64) void {
    if (comptime !is_wasm) {
        std.Io.sleep(io, .fromNanoseconds(@intCast(duration_ns)), .awake) catch {};
    }
}

pub fn nanoTimestamp(io: Io) i128 {
    if (comptime is_wasm) {
        return wasm_clock_ns;
    } else {
        return std.Io.Clock.now(.real, io).nanoseconds;
    }
}

var wasm_local_seconds: i64 = 0;

pub fn setWasmLocalSeconds(seconds: i64) void {
    wasm_local_seconds = seconds;
}

/// Wall-clock time in the local time zone, as seconds since 1970.
pub fn localSeconds(io: Io) i64 {
    if (comptime is_wasm) return wasm_local_seconds;
    const utc: i64 = @intCast(@divFloor(nanoTimestamp(io), std.time.ns_per_s));
    return utc + utcOffsetSeconds(utc);
}

fn utcOffsetSeconds(utc: i64) i64 {
    if (comptime builtin.target.os.tag == .windows) {
        var utc_ft: win.FILETIME = undefined;
        var local_ft: win.FILETIME = undefined;
        win.GetSystemTimeAsFileTime(&utc_ft);
        if (win.FileTimeToLocalFileTime(&utc_ft, &local_ft) == 0) return 0;
        // FILETIME counts 100 ns ticks
        return @divTrunc(win.ticks(local_ft) - win.ticks(utc_ft), 10_000_000);
    } else {
        var tm: libc.Tm = undefined;
        const t: c_long = @intCast(utc);
        return if (libc.localtime_r(&t, &tm) == null) 0 else tm.gmtoff;
    }
}

const win = struct {
    const FILETIME = extern struct { low: u32, high: u32 };
    extern "kernel32" fn GetSystemTimeAsFileTime(ft: *FILETIME) callconv(.winapi) void;
    extern "kernel32" fn FileTimeToLocalFileTime(utc: *const FILETIME, local: *FILETIME) callconv(.winapi) c_int;
    fn ticks(ft: FILETIME) i64 {
        return @bitCast((@as(u64, ft.high) << 32) | ft.low);
    }
};

const libc = struct {
    /// Layout shared by glibc, musl, macOS and the BSDs
    const Tm = extern struct {
        fields: [9]c_int,
        gmtoff: c_long,
        zone: ?[*:0]const u8,
    };
    extern "c" fn localtime_r(t: *const c_long, result: *Tm) ?*Tm;
};
