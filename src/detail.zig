//! How much is sent to the terminal: the frame rate and the shading detail,
//! and when to change them.
//!
//! Some terminals take long to draw a screen in which nearly every cell has
//! its own color and weight. Terminal.app on macOS is one: at high speeds it
//! falls behind what the rain sends, and the rain then moves in jumps. It
//! stalls for a tenth of a second and more to draw such a screen, however few
//! frames it is sent, but fewer frames waste less of its time, so they are
//! the first thing to give up: the rain falls at most 25 rows a second, and
//! 30 frames show every step of it. Lower detail levels then trade shading
//! for cells that look more alike, which such a terminal draws much faster,
//! starting with bold: bold glyphs outside ASCII cost it ten times the rest.

const std = @import("std");

pub const Detail = enum(u8) {
    full,
    /// Brighter instead of bold
    plain,
    /// Brighter instead of bold, half of the gradient steps
    medium,
    /// Brighter instead of bold, a quarter of the gradient steps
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
        return if (self == lowest) self else @fromBackingInt(@intCast(@backingInt(self) + 1));
    }

    pub fn higher(self: Detail) Detail {
        return if (self == .full) self else @fromBackingInt(@intCast(@backingInt(self) - 1));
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

    /// The pair for a cell of a stream that full detail draws with pair `p`,
    /// bold or not. Bold is only drawn at full detail: a bold glyph outside
    /// ASCII is what a slow terminal takes longest over. Below that, what was
    /// bold is a little brighter instead, which keeps the sparkle of the rain.
    /// By a sixth of its own brightness: the same step for all would turn the
    /// cells of a dim tail, where bold hardly shows, into bright specks that
    /// seem to hang there by themselves. Flat has one color and no room for it.
    pub fn streamPair(self: Detail, p: c_int, bold: bool, brightest: c_int) c_int {
        const lift = bold and self != .full and self != .flat and p >= 1 and p <= brightest;
        const lifted = if (lift) @min(p + @divTrunc(p, 6), brightest) else p;
        return self.pair(lifted, brightest);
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

/// Frame rates the `f` key steps through, after auto.
pub const FPS_STEPS = [_]u16{ 120, 60, 30, 20 };
pub const FPS_MIN: u16 = 5;
pub const FPS_MAX: u16 = 240;
/// What auto runs at, then what it falls back to for a terminal that is
/// behind. The rain falls at most 25 rows a second, so the last one starts to
/// skip rows at the highest speeds; below it the detail goes instead.
pub const FPS_AUTO = [_]u16{ 60, 30, 20 };

/// The next rate down that list, null at its end.
pub fn autoFpsLower(fps: u16) ?u16 {
    for (FPS_AUTO) |step| if (step < fps) return step;
    return null;
}

/// The next rate up that list, null at its start.
pub fn autoFpsHigher(fps: u16) ?u16 {
    var i = FPS_AUTO.len;
    while (i > 0) : (i -= 1) if (FPS_AUTO[i - 1] > fps) return FPS_AUTO[i - 1];
    return null;
}

/// "auto" or a number: null if it is neither, else the choice (null: auto).
pub fn parseFps(str: []const u8) ??u16 {
    if (std.mem.eql(u8, str, "auto")) return @as(?u16, null);
    const fps = std.fmt.parseInt(u16, str, 10) catch return null;
    if (fps < FPS_MIN or fps > FPS_MAX) return null;
    return @as(?u16, fps);
}

/// The next choice in the order the `f` key steps through: auto (null), then
/// the steps from fastest to slowest, and around again. A rate that is not
/// one of the steps moves to the nearest one in that direction.
pub fn cycleFps(choice: ?u16, forward: bool) ?u16 {
    const fps = choice orelse return if (forward) FPS_STEPS[0] else FPS_STEPS[FPS_STEPS.len - 1];
    if (forward) {
        for (FPS_STEPS) |step| if (step < fps) return step;
    } else {
        var i = FPS_STEPS.len;
        while (i > 0) : (i -= 1) if (FPS_STEPS[i - 1] > fps) return FPS_STEPS[i - 1];
    }
    return null;
}

/// Watches how long the terminal takes to accept each frame and says when to
/// send it less, or more again. A terminal that keeps up takes a frame well
/// within the time until the next one; one that is behind leaves the write
/// waiting past it.
pub const Governor = struct {
    pub const Step = enum { lower, raise };

    window_ns: u64 = 0,
    write_ns: u64 = 0,
    late_ns: u64 = 0,
    behind_windows: u32 = 0,
    calm_windows: u32 = 0,
    /// Calm windows to see before trying to raise
    raise_after: u32 = RAISE_AFTER_MIN,
    windows_since_raise: u32 = std.math.maxInt(u32),

    const WINDOW_NS: u64 = std.time.ns_per_s;
    /// Share of a window by which writes overran their frames: at 0.1 the
    /// terminal shows about nine frames for every ten it is sent
    const BEHIND: f32 = 0.1;
    /// Share of a window spent writing. A terminal busy more than this would
    /// not take a raise, which costs it up to half as much again
    const CALM: f32 = 0.35;
    /// One slow second can be anything, a window being dragged for one
    const LOWER_AFTER: u32 = 2;
    const RAISE_AFTER_MIN: u32 = 10;
    const RAISE_AFTER_MAX: u32 = 320;
    /// Having to lower this soon after a raise means the raise was wrong
    const RAISE_FAILED_WITHIN: u32 = 6;
    /// A frame this long is the process being stopped or the machine asleep
    const IGNORE_FRAME_NS: u64 = 10 * std.time.ns_per_s;

    /// Call once per frame with its whole duration, the part of it spent
    /// writing to the terminal, and the duration it was meant to have.
    pub fn frame(self: *Governor, frame_ns: u64, write_ns: u64, target_ns: u64, can_lower: bool, can_raise: bool) ?Step {
        if (frame_ns > IGNORE_FRAME_NS) {
            self.window_ns = 0;
            self.write_ns = 0;
            self.late_ns = 0;
            return null;
        }
        const wrote = @min(write_ns, frame_ns);
        self.window_ns += frame_ns;
        self.write_ns += wrote;
        self.late_ns += wrote -| target_ns;
        if (self.window_ns < WINDOW_NS) return null;

        const window: f32 = @floatFromInt(self.window_ns);
        const late = @as(f32, @floatFromInt(self.late_ns)) / window;
        const busy = @as(f32, @floatFromInt(self.write_ns)) / window;
        // A single frame can block for several windows' worth of time
        const windows: u32 = @intCast(self.window_ns / WINDOW_NS);
        self.window_ns = 0;
        self.write_ns = 0;
        self.late_ns = 0;
        self.windows_since_raise +|= windows;

        if (late > BEHIND) {
            self.calm_windows = 0;
            self.behind_windows +|= windows;
            if (self.behind_windows < LOWER_AFTER or !can_lower) return null;
            // Still behind after this, and the next window lowers it again
            self.behind_windows = LOWER_AFTER - 1;
            if (self.windows_since_raise <= RAISE_FAILED_WITHIN) {
                self.raise_after = @min(self.raise_after * 2, RAISE_AFTER_MAX);
            }
            return .lower;
        }

        self.behind_windows = 0;
        if (busy >= CALM) {
            self.calm_windows = 0;
            return null;
        }
        self.calm_windows +|= windows;
        if (self.calm_windows < self.raise_after or !can_raise) return null;
        self.calm_windows = 0;
        self.windows_since_raise = 0;
        return .raise;
    }

    /// The load changed (speed, window size), so what was learned about what
    /// the terminal can take no longer holds.
    pub fn loadChanged(self: *Governor) void {
        self.raise_after = RAISE_AFTER_MIN;
        self.calm_windows = 0;
    }
};
