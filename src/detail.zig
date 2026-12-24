//! How much of the shading is sent to the terminal, and when to change it.
//!
//! Some terminals take long to draw a screen in which nearly every cell has
//! its own color and weight. Terminal.app on macOS is one: under load it can
//! fall several times behind what the rain sends at high speeds, and the rain
//! then moves in jumps. Lower levels trade shading for cells that change less
//! often and look more alike, which such a terminal draws much faster.

const std = @import("std");

pub const Detail = enum(u8) {
    full,
    /// No bold
    plain,
    /// No bold, half of the gradient steps
    medium,
    /// No bold, a quarter of the gradient steps
    low,
    /// No bold, one color for the stream and one for its head
    flat,

    pub const lowest: Detail = .flat;

    pub fn name(self: Detail) []const u8 {
        return @tagName(self);
    }

    pub fn parse(str: []const u8) ?Detail {
        return std.meta.stringToEnum(Detail, str);
    }

    pub fn lower(self: Detail) Detail {
        return if (self == lowest) self else @enumFromInt(@intFromEnum(self) + 1);
    }

    pub fn higher(self: Detail) Detail {
        return if (self == .full) self else @enumFromInt(@intFromEnum(self) - 1);
    }

    /// Map a gradient pair, 1 (dimmest) to `brightest`, onto the pairs this
    /// level uses. The stepped levels round up, so that nothing gets dimmer.
    pub fn pair(self: Detail, p: c_int, brightest: c_int) c_int {
        if (p < 1 or p > brightest) return p;
        const step: c_int = switch (self) {
            .full, .plain => return p,
            .medium => 2,
            .low => 4,
            .flat => return @max(@divTrunc(brightest * 2, 3), 1),
        };
        if (brightest <= step) return p;
        return @min((@divTrunc(p - 1, step) + 1) * step, brightest);
    }
};

/// The next choice in the order the `d` key steps through: auto (null), then
/// the levels from full to flat, and around again.
pub fn cycle(choice: ?Detail, forward: bool) ?Detail {
    const level = choice orelse return if (forward) .full else Detail.lowest;
    if (level == (if (forward) Detail.lowest else .full)) return null;
    return if (forward) level.lower() else level.higher();
}

pub fn choiceName(choice: ?Detail) []const u8 {
    return if (choice) |level| level.name() else "auto";
}

/// Picks the detail level from how long the terminal takes to accept each
/// frame. A terminal that keeps up takes the output at once; one that is
/// behind leaves the write waiting, and that wait is what is measured here.
pub const Governor = struct {
    window_ns: u64 = 0,
    busy_ns: u64 = 0,
    saturated_windows: u32 = 0,
    calm_windows: u32 = 0,
    /// Calm windows to see before trying a higher level
    raise_after: u32 = RAISE_AFTER_MIN,
    windows_since_raise: u32 = std.math.maxInt(u32),

    const WINDOW_NS: u64 = std.time.ns_per_s;
    /// Share of a window spent waiting for the terminal
    const SATURATED: f32 = 0.5;
    const CALM: f32 = 0.15;
    /// One slow second can be anything, a window being dragged for one
    const LOWER_AFTER: u32 = 2;
    const RAISE_AFTER_MIN: u32 = 10;
    const RAISE_AFTER_MAX: u32 = 320;
    /// Having to lower this soon after a raise means the raise was wrong
    const RAISE_FAILED_WITHIN: u32 = 6;
    /// A frame this long is the process being stopped or the machine asleep
    const IGNORE_FRAME_NS: u64 = 10 * std.time.ns_per_s;

    /// Call once per frame with its whole duration and the part of it spent
    /// writing to the terminal. Returns the level to switch to, if any.
    pub fn frame(self: *Governor, frame_ns: u64, write_ns: u64, current: Detail) ?Detail {
        if (frame_ns > IGNORE_FRAME_NS) {
            self.window_ns = 0;
            self.busy_ns = 0;
            return null;
        }
        self.window_ns += frame_ns;
        self.busy_ns += @min(write_ns, frame_ns);
        if (self.window_ns < WINDOW_NS) return null;

        const share = @as(f32, @floatFromInt(self.busy_ns)) / @as(f32, @floatFromInt(self.window_ns));
        // A single frame can block for several windows' worth of time
        const windows: u32 = @intCast(self.window_ns / WINDOW_NS);
        self.window_ns = 0;
        self.busy_ns = 0;
        self.windows_since_raise +|= windows;

        if (share > SATURATED) {
            self.calm_windows = 0;
            self.saturated_windows +|= windows;
            if (self.saturated_windows < LOWER_AFTER or current == Detail.lowest) return null;
            // Still behind after this, and the next window lowers it again
            self.saturated_windows = LOWER_AFTER - 1;
            if (self.windows_since_raise <= RAISE_FAILED_WITHIN) {
                self.raise_after = @min(self.raise_after * 2, RAISE_AFTER_MAX);
            }
            return current.lower();
        }

        self.saturated_windows = 0;
        if (share >= CALM) {
            self.calm_windows = 0;
            return null;
        }
        self.calm_windows +|= windows;
        if (self.calm_windows < self.raise_after or current == .full) return null;
        self.calm_windows = 0;
        self.windows_since_raise = 0;
        return current.higher();
    }

    /// The load changed (speed, window size), so what was learned about which
    /// level the terminal can take no longer holds.
    pub fn loadChanged(self: *Governor) void {
        self.raise_after = RAISE_AFTER_MIN;
        self.calm_windows = 0;
    }
};
