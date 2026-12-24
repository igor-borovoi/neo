# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

neo-zig is a Zig port of the original neo C++ program that recreates the digital rain effect from "The Matrix". It renders random characters streaming down the terminal using ncurses, and also compiles to WebAssembly for browser rendering onto a canvas.

## Build Commands

```bash
zig build              # Build the executable (output: ./zig-out/bin/neo-zig)
zig build run          # Build and run with default settings
zig build run -- -c gold --charset katakana  # Run with arguments
zig build test         # Run the test suite
zig build bench        # Run performance benchmark
zig build wasm         # Build the browser bundle (output: ./zig-out/web/)
zig build serve -- zig-out/web 8000  # Serve the wasm bundle over HTTP (Zig static server, no Python)
```

A `Taskfile.yml` wraps these for the [Task](https://taskfile.dev) runner: `task build|run|test|bench|wasm|serve|web`. Plain `task` (default) builds the wasm bundle and serves it at http://localhost:8000 (`PORT=...` to override). `task dev` (native) and `task web:dev` (browser) are watch modes that rebuild on source changes; the web page auto-reloads via a localhost-only HEAD poll in `web/neo.js`.

**Dependencies**: Zig 0.17.1, ncurses development library (`libncurses-dev` on Debian/Ubuntu, `ncurses` on Arch, built-in on macOS). The wasm and Windows targets need no ncurses; Windows cross-compiles with `zig build -Dtarget=x86_64-windows` (or `aarch64-windows`). Serve `zig-out/web/` over HTTP for the wasm build with the bundled Zig server: `zig build serve -- zig-out/web 8000` (or `task serve`). It is a minimal static file server (`src/serve.zig`) supporting GET/HEAD — no Python or other runtime needed.

Zig has no `@cImport`; the ncurses API comes in as translate-c modules that `build.zig` builds from `src/c_curses.h` (imported as `c`) and, on macOS only, `src/c_term.h` (imported as `c_term`). Explicit-target macOS builds (release CI pins `aarch64-macos.11.0`) must pass `-Dmacos-sdk="$(xcrun --show-sdk-path)"` so the compiler and linker find Apple's SDK.

Time and I/O go through `std.Io`. `src/time.zig` is a thin compat shim wrapping `std.Io.Clock` with a `std.time.Instant`-shaped surface (`now(io)`, `since()`, `order()`, plus `sleep(io, ns)` and `nanoTimestamp(io)` helpers). `Cloud` carries an `io` field typed `time.Io`; on native that is `std.Io` (passed down from `std.process.Init`), on wasm it collapses to an empty struct and the JS host feeds wall-clock time via `time.setWasmClock` each frame.

## Architecture

### Core Components

- **main.zig** - Native entry point, argument parsing, main event loop; terminal-agnostic, all terminal access goes through `term.zig` (`initTerm`/`endTerm`/`getKey`/`refresh`/overlay helpers)
- **cloud.zig** - `Cloud` struct that orchestrates all droplets and manages the rain effect; the `Droplet` struct (individual falling streams) is nested inside it. Renders only through `term.zig`, never ncurses directly
- **term.zig** - Rendering backend dispatcher, comptime-selected by target: `term_curses.zig` (Unix-like, imports the translated ncurses module `c`), `term_win.zig` (Windows: Win32 console API + VT escape sequences, no ncurses; draws into a back buffer and `refresh` sends only the cells that changed), or `term_web.zig` (wasm: cell grid + draw-op buffer). The non-curses backends share `palette.zig` (xterm-256 -> RGB with `init_color` overrides)
- **wasm_main.zig** - WebAssembly exports (`neoInit`/`neoReset`/`neoFrame`/`neoOnKey`/`neoSetDetail`/`neoSetFps`/...); the JS host owns the requestAnimationFrame loop and reads draw ops as (pos, codepoint, rgb|bold) u32 triples from wasm memory
- **detail.zig** - What is sent to the terminal: the frame rate (`--fps`, `f` key; auto steps 60, 30, 20) and the `Detail` levels (`--detail`, `d` key; full, plain, medium, low, flat: bold goes first, replaced by a brighter pair, then gradient steps), plus the `Governor`. Terminal.app on macOS is slow to lay out rows in which every cell has its own color, and far slower when some are bold non-ASCII glyphs, so at high speeds it falls behind. `main.zig` times each `term.refresh()` (`Quality` struct); when writes overrun their frames the governor says lower (frame rate first, then detail), and raise again when the terminal has room to spare. A value set by flag or key is left alone. `Cloud.getAttr` applies the detail. On wasm there is no governor: the keys and the `detail`/`fps` URL parameters set both, and `web/neo.js` skips animation frames for the rate
- **controls.zig** - Charset and color cycle order and names, shared by main.zig and wasm_main.zig
- **message.zig** - `MessageLayer`: hidden big-letter mask (5x7 font, word wrap, auto scale, timing). `Cloud.getAttr` highlights rain inside letters and dims the rest; letter cells hold their character after a stream passes
- **template.zig** - Expands `{time}` / `{date}` (optionally `{time:HH:mm}`) and the `{until:18:00}` countdown in messages; local time comes from `time.localSeconds`
- **config.zig** - Settings file (`~/.config/neo-zig/config.toml`, Windows `%APPDATA%\neo-zig\config.toml`): its path, starting content and a parser for the TOML subset it uses. `main.zig` loads it at startup, writing it if missing; it defines the `custom` color (`Cloud.custom_theme`) as hex colors. The file is not used on wasm, where the page passes the colors from URL parameters
- **cheatsheet.zig** - Centered box listing the keys, drawn by `main.zig` while paused (native only; the web page has an HTML panel)
- **editor.zig** - Centered TUI box for editing the message (native only; the web page uses an HTML input)
- **types.zig** - Enums and type definitions (Charset, Color, ColorMode, etc.)
- **benchmark.zig** - Performance benchmarking utilities
- **test.zig** - Test suite
- **web/** - Static browser host (`index.html`, `neo.js`): canvas rendering, keyboard forwarding, URL-param options (`?color=...&charset=...&speed=...&seed=...`)
- **droplet.zig, test_simple.zig, matrix_simple.zig** - Legacy files, not imported by any build target

### Object Pool Pattern

The codebase uses pre-allocated pools for performance (avoids dynamic allocation during animation):
- **Droplet pool**: ~2x the number of terminal columns
- **Character pool**: 2048 pre-generated random characters
- **Glitch pool**: 1024 positions for glitch effects

### Rendering Optimization

Each Droplet tracks `head_cur_line` vs `head_put_line` and `tail_cur_line` vs `tail_put_line` to minimize redraws - only changed positions are redrawn each frame.

### Main Loop Flow

```
main() → initCurses() → Cloud.init() → Cloud.reset()
       ↓
  Event loop: Cloud.rain() → advance droplets → draw changes → handle input
```

## Key Functions

- `Cloud.rain()` - Main simulation step: advances and draws all active droplets
- `Cloud.spawnDroplets()` - Creates new droplets based on spawn rate
- `Droplet.advance()` - Updates droplet position with fractional tracking
- `Droplet.draw()` - Renders droplet characters via the `term` backend
- `term.initTerm()` - Per-backend terminal setup; detects and returns the effective color mode

## Visual Effects

The default configuration mimics the movie aesthetic:
- **Mix charset** - 80% Katakana, 10% Cyrillic, 6% Braille, 4% ASCII (default)
- **Distance-from-head shading** - Characters gradually fade from bright (near head) to dim (at tail)
- **Glow effect** - Leading 3-6 characters near the head get extra brightness with bold
- **Linear brightness falloff** - Smooth, gradual fade across the entire trail

### Truecolor Support (Kitty, iTerm2, etc.)
In truecolor terminals, the effect uses a 16-step RGB gradient:
- Dark green at the tail → bright green → white-green glow at the head
- Custom RGB colors defined in `setColor()` at cloud.zig:875

The `getAttr()` function in cloud.zig:1442 controls all brightness/color calculations based on `ShadingMode`.

## Interactive Controls

- `q` - Quit (web: pauses instead, a page does not quit)
- `ESC` - Same as `q`
- `Space` - Pause/Resume, same as `p`
- `p` - Pause/Resume. While paused the keys are listed in a centered box (`cheatsheet.zig`; an HTML panel on the web)
- `r` - Restart as launched: restores speed, density, color, charset and message (`Cloud.restart`), ends a pause
- `Enter` - Add/edit the hidden message
- `↑` / `↓` - Increase/decrease fall speed (1-100; independent of the frame rate)
- `←` / `→` - Cycle through charsets
- `c` / `Shift+C` - Next/previous color
- `+` / `-` - More/less rain (`--density`, 0.1-1.0 of the usual amount; `Cloud.setDensity` scales the spawn rate along a curve, since the usual rate is far past what the columns can take)
- `d` / `Shift+D` - Next/previous shading detail (auto, full, plain, medium, low, flat; no auto on wasm). `r` restores the launch value
- `f` / `Shift+F` - Next/previous frame rate (auto, 120, 60, 30, 20; on wasm auto is the display's rate). `r` restores the launch value
