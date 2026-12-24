//! WebAssembly entry point. The JS host (web/neo.js) drives the simulation:
//! it owns the requestAnimationFrame loop, feeds wall-clock time into
//! `neoFrame`, reads back the draw-op buffer, and forwards keyboard input.
const std = @import("std");
const types = @import("types.zig");
const cloud_mod = @import("cloud.zig");
const controls = @import("controls.zig");
const config = @import("config.zig");
const detail_mod = @import("detail.zig");
const term = @import("term_web.zig");
const time = @import("time.zig");

pub const KEY_UP: u32 = 0x101;
pub const KEY_DOWN: u32 = 0x102;
pub const KEY_RIGHT: u32 = 0x103;
pub const KEY_LEFT: u32 = 0x104;

const KeyResult = enum(u32) { none, pause, reset, speed, charset, color, detail, fps, density };

var cloud: cloud_mod.Cloud = undefined;
var color: types.Color = .GREEN;
var charset_name: []const u8 = "mix";
var color_name: []const u8 = "green";
var message_buf: [256]u8 = undefined;
// Nothing lowers these by itself here: a canvas keeps up. They are the user's
// to set, with the keys or in the URL.
var detail_startup: detail_mod.Detail = .full;
/// Frames a second, null for every frame the display shows. The host does the pacing.
var fps: ?u16 = null;
var fps_startup: ?u16 = null;

export fn neoInit(seed_lo: u32, seed_hi: u32, color_id: u32, charset_id: u32, speed: f32) void {
    cloud = cloud_mod.Cloud.init(std.heap.wasm_allocator, .{}, .TRUECOLOR, false);
    const seed = (@as(u64, seed_hi) << 32) | seed_lo;
    cloud.setSeed(if (seed == 0) 0x1234567 else seed);
    cloud.charset = std.enums.fromInt(types.Charset, charset_id) orelse .MIX;
    charset_name = controls.charsetName(cloud.charset);
    color = std.enums.fromInt(types.Color, color_id) orelse .GREEN;
    color_name = controls.colorName(color);
    if (speed > 0) cloud.setSpeed(speed);
    cloud.color = color;
    cloud.saveStartupSettings() catch return;
}

/// The detail level to start with and to restart to, by its place in
/// `detail.Detail`. After `neoInit`.
export fn neoSetDetail(level: u32) void {
    detail_startup = std.enums.fromInt(detail_mod.Detail, level) orelse .full;
    cloud.detail = detail_startup;
}

/// How much rain falls to start with and to restart to, 1.0 for the usual
/// amount. After `neoInit`.
export fn neoSetDensity(density: f32) void {
    cloud.setDensity(density);
    cloud.saveStartupSettings() catch return;
}

/// The frame rate to start with and to restart to, 0 for the display's own.
export fn neoSetFps(rate: u32) void {
    fps_startup = if (rate == 0) null else @intCast(std.math.clamp(rate, detail_mod.FPS_MIN, detail_mod.FPS_MAX));
    fps = fps_startup;
}

/// The custom color has no settings file here: the host may replace its
/// defaults, after `neoInit` and before `neoReset`, with at least two colors.
export fn neoCustomClear() void {
    cloud.custom_theme.len = 0;
}

export fn neoCustomAdd(rgb: u32) void {
    const theme = &cloud.custom_theme;
    if (theme.len == config.MAX_COLORS) return;
    theme.colors[theme.len] = @intCast(rgb & 0xFFFFFF);
    theme.len += 1;
}

/// The color of message letters, negative to shade them like the rain.
export fn neoCustomMessage(rgb: i32) void {
    cloud.custom_theme.message = if (rgb < 0) null else @intCast(rgb & 0xFFFFFF);
}

/// The host writes UTF-8 text here, then calls `neoSetMessage` with its length
/// (before `neoReset`, which lays the message out).
export fn neoMessageBuf() [*]u8 {
    return &message_buf;
}

export fn neoMessageBufLen() u32 {
    return message_buf.len;
}

export fn neoSetMessage(len: u32) void {
    cloud.setMessage(message_buf[0..@min(len, message_buf.len)]) catch return;
    cloud.saveStartupSettings() catch return;
}

/// Replace the message and resume if paused; length 0 removes it.
export fn neoShowMessage(len: u32, now_ms: f64) void {
    setClock(now_ms);
    if (cloud.pause) cloud.togglePause();
    cloud.showMessage(message_buf[0..@min(len, message_buf.len)]) catch return;
}

/// Set the screen size. After the first call this keeps the rain already falling.
export fn neoReset(lines: u32, cols: u32, now_ms: f64) void {
    setClock(now_ms);
    term.setSize(@intCast(@min(lines, 0xFFFF)), @intCast(@min(cols, 0xFFFF)));
    (if (cloud.col_stat.items.len == 0) cloud.reset() else cloud.resize()) catch return;
    cloud.setColor(color) catch return;
}

export fn neoFrame(now_ms: f64) u32 {
    setClock(now_ms);
    term.beginFrame();
    if (cloud.raining) cloud.rain();
    term.endFrame();
    return @intCast(term.opsLen());
}

export fn neoOnKey(code: u32, now_ms: f64) u32 {
    setClock(now_ms);
    const result: KeyResult = switch (code) {
        'r' => blk: {
            cloud.restart() catch break :blk .none;
            color = cloud.color;
            color_name = controls.colorName(color);
            charset_name = controls.charsetName(cloud.charset);
            cloud.setDetail(detail_startup);
            fps = fps_startup;
            break :blk .reset;
        },
        'd', 'D' => blk: {
            // There is no auto to pass through here, the levels go straight around
            const forward = code == 'd';
            const wrapped: detail_mod.Detail = if (forward) .full else detail_mod.Detail.lowest;
            cloud.setDetail(detail_mod.cycle(cloud.detail, forward) orelse wrapped);
            break :blk .detail;
        },
        'f', 'F' => blk: {
            fps = detail_mod.cycleFps(fps, code == 'f');
            break :blk .fps;
        },
        '+', '=', '-', '_' => blk: {
            cloud.stepDensity(code == '+' or code == '=');
            break :blk .density;
        },
        // A page cannot quit, so `q` and Esc pause too
        'p', ' ', 'q', 27 => blk: {
            cloud.togglePause();
            break :blk .pause;
        },
        'c', 'C' => blk: {
            color = if (code == 'c') controls.cycleColorForward(color) else controls.cycleColorBackward(color);
            cloud.setColor(color) catch break :blk .none;
            color_name = controls.colorName(color);
            cloud.force_draw_everything = true;
            break :blk .color;
        },
        KEY_UP => blk: {
            cloud.speedUp();
            break :blk .speed;
        },
        KEY_DOWN => blk: {
            cloud.speedDown();
            break :blk .speed;
        },
        KEY_RIGHT => blk: {
            cloud.setCharset(controls.cycleCharsetForward(cloud.charset));
            charset_name = controls.charsetName(cloud.charset);
            break :blk .charset;
        },
        KEY_LEFT => blk: {
            cloud.setCharset(controls.cycleCharsetBackward(cloud.charset));
            charset_name = controls.charsetName(cloud.charset);
            break :blk .charset;
        },
        else => .none,
    };
    return @intFromEnum(result);
}

export fn neoOpsPtr() [*]const u32 {
    return term.opsPtr();
}

export fn neoClearRequested() u32 {
    return @intFromBool(term.clearRequested());
}

export fn neoSpeed() f32 {
    return cloud.speed;
}

export fn neoDensity() f32 {
    return cloud.density;
}

export fn neoDetailNamePtr() [*]const u8 {
    return cloud.detail.name().ptr;
}

export fn neoDetailNameLen() u32 {
    return @intCast(cloud.detail.name().len);
}

/// Frames a second the host should show, 0 for every frame of the display.
export fn neoFps() u32 {
    return fps orelse 0;
}

export fn neoPaused() u32 {
    return @intFromBool(cloud.pause);
}

export fn neoCharsetNamePtr() [*]const u8 {
    return charset_name.ptr;
}

export fn neoCharsetNameLen() u32 {
    return @intCast(charset_name.len);
}

/// 0xRRGGBB for the notices and the message box
export fn neoHudColor() u32 {
    return term.hudRgb();
}

export fn neoColorNamePtr() [*]const u8 {
    return color_name.ptr;
}

export fn neoColorNameLen() u32 {
    return @intCast(color_name.len);
}

/// Local wall-clock time as seconds since 1970, for {time} and {date}. The host
/// sets it before the first message and on every frame.
export fn neoSetLocalTime(seconds: f64) void {
    time.setWasmLocalSeconds(@intFromFloat(seconds));
}

fn setClock(now_ms: f64) void {
    time.setWasmClock(@intFromFloat(now_ms * std.time.ns_per_ms));
}
