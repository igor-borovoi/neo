# neo-zig

![WAKE UP NEO revealed in the rain](assets/message_wake_up_neo.png)

**WARNING: neo may cause discomfort and seizures in people with photosensitive epilepsy. User discretion is advised.**

**neo-zig** is a Zig port of [neo](https://github.com/st3w/neo), recreating the digital rain effect from "The Matrix". Streams of random characters will endlessly scroll down your terminal screen.

## Features

- Simulates the Matrix digital rain effect
- Multiple color themes (green, gold, red, blue, cyan, purple, pink, rainbow, etc.)
- Multiple character sets:
  - Mix (default: 60% Katakana, 20% Cyrillic, 12% Braille, 8% ASCII)
  - Katakana (Japanese)
  - ASCII, Extended ASCII (adds accented letters and symbols)
  - English (letters, digits, punctuation)
  - Cyrillic (Russian)
  - Greek
  - Hebrew
  - Arabic
  - Devanagari (Hindi)
  - Braille
  - Runic
  - Binary (0s and 1s)
  - Hexadecimal
- Supports 16/256 colors and truecolor
- Handles terminal resizing
- Async mode for varying column speeds
- Hidden messages: big letters revealed by the rain as it falls
- Live clock, date and countdown: `{time}`, `{date}`, `{until:18:00}`
- Benchmark mode for performance testing

## Hidden Messages

The rain reveals your text as it falls through it. Start with `--message="WAKE UP NEO"`, or press `Enter` while it is running.

| | |
|---|---|
| ![Ticking clock in gold](assets/message_clock.png)<br>Ticking clock: `--message="{time}" -c gold` | ![Countdown in cyan](assets/message_countdown.png)<br>Countdown: `--message="LUNCH IN {until:12:30}" -c cyan` |
| ![Message editor box](assets/message_editor.png)<br>Press `Enter` to edit the message live | ![HELLO NEO in vaporwave colors](assets/message_vaporwave.png)<br>Any color theme: `--message="HELLO NEO" -c vaporwave` |

Screenshots are from the browser version; the terminal shows the same effect.

## Quick Start

No Zig required — download and run with a single command:

```bash
curl -fsSL https://raw.githubusercontent.com/igor-borovoi/neo/main/install.sh | bash
```

Or run without installing:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/igor-borovoi/neo/main/run.sh)
```

Supports macOS (ARM) and Linux (x86\_64 & aarch64).

On Windows 10+ (x86\_64 & aarch64), install from PowerShell:

```powershell
irm https://raw.githubusercontent.com/igor-borovoi/neo/main/install.ps1 | iex
```

Or run without installing:

```powershell
irm https://raw.githubusercontent.com/igor-borovoi/neo/main/run.ps1 | iex
```

From cmd, wrap either one: `powershell -c "irm https://raw.githubusercontent.com/igor-borovoi/neo/main/run.ps1 | iex"`. You can also download the `.exe` from the [latest release](https://github.com/igor-borovoi/neo/releases/latest). Windows Terminal is recommended.

### Uninstall

The installer adds a single file. The app itself writes one more, its settings file, on the first run: delete the `neo-zig` folder in `~/.config` (Windows: `%APPDATA%`) to remove that too.

Linux and macOS (add `sudo` before `rm` if permission is denied):

```bash
rm "$(command -v neo-zig)"
```

If `neo-zig` is not found, delete it from `/usr/local/bin` or `~/.local/bin`.

Windows, in PowerShell:

```powershell
Remove-Item -Recurse "$env:LOCALAPPDATA\Programs\neo-zig"
```

If you added that folder to your PATH, remove the entry too. If you installed to your own `INSTALL_DIR`, delete only `neo-zig` (or `neo-zig.exe`) from that folder.

## Prerequisites

**neo-zig** works on Linux and other UNIX-like operating systems (macOS, FreeBSD) via ncurses, and natively on Windows 10+ via the built-in console VT support (Windows Terminal recommended).

Required (only if building from source):
- [Zig](https://ziglang.org/download/) 0.17.1
- ncurses development library (`libncurses-dev` on Debian/Ubuntu, `ncurses` on Arch); not needed on Windows

For Unicode characters, use a font that supports the character set you want to display and ensure your locale is set to UTF-8.

## Building

```bash
git clone https://github.com/YOUR_USERNAME/neo-zig.git
cd neo-zig
zig build
```

The binary will be at `./zig-out/bin/neo-zig`.

### Task Runner

If you have [Task](https://taskfile.dev) installed, every build command has a shortcut:

```bash
task            # Build the wasm bundle and serve it in the browser
task web        # Same as above
task serve      # Serve an already-built wasm bundle (no rebuild)
task wasm       # Build the WebAssembly bundle into zig-out/web
task build      # Build the native executable
task run        # Build and run; pass args after --, e.g. task run -- -c gold
task test       # Run the test suite
task bench      # Run the performance benchmark
```

For development there are two watch modes:

```bash
task dev        # Native: rebuilds and restarts the app when src/ changes
task web:dev    # Browser: serves the wasm build, rebuilds on src/ or web/
                # changes, and the open page reloads itself automatically
```

While `task web:dev` is running it accepts hotkeys: `o` or `Space` opens the page in the browser, `r` forces a rebuild, `h` shows the hotkey list, and `q`, `Esc`, or `Ctrl+C` stops the server.

For `task dev`, quitting the app (`q`) also stops the watcher, and `Ctrl+C` works at any time.

The web server port defaults to 8000; override with `task web:dev PORT=9000` (works for `web` and `serve` too).

Both watch modes also run natively on Windows, from PowerShell or cmd, with the same hotkeys. There they use PowerShell scripts (`scripts/dev.ps1`, `scripts/web-dev-keys.ps1`) in place of the bash ones, so they need only Zig and Task, not WSL or Git Bash.

## Running in the Browser (WebAssembly)

The same Zig simulation compiles to `wasm32-freestanding` and runs in any modern browser, rendered onto a canvas. One command builds and serves it:

```bash
task            # then open http://localhost:8000
```

Or without Task:

```bash
zig build wasm
python3 -m http.server -d zig-out/web 8000
# open http://localhost:8000
```

No ncurses needed for this target; a small JS host (`web/neo.js`) drives the frame loop, draws the cell updates emitted by the wasm module, and forwards keyboard input. All interactive controls work in the browser (pause, reset, speed, charset, color, detail and frame rate cycling).

Options are passed via URL query parameters:

```
http://localhost:8000/?color=gold&charset=katakana&speed=30&seed=42
```

- `color` - green, green2, green3, gold, red, blue, cyan, yellow, orange, purple, pink, pink2, rainbow, vaporwave, gray, custom
- `colors`, `message-color` - the custom color's own colors, as hex without the `#`: `?colors=0b3d2e,19d38f,ffffff&message-color=ffd166` (`message-color=gradient` shades the letters like the rain)
- `charset` - mix, katakana, ascii, extended, english, digits, punc, cyrillic, greek, arabic, hebrew, devanagari, braille, runic, binary, hex
- `speed` - fall speed (1-100, default 20)
- `density` - how much rain falls, 0.1-1.0 of the usual amount (default 1.0)
- `detail` - shading detail: full (default), plain, medium, low, flat
- `fps` - frames a second, 5-240 (default: the display's own rate)
- `message` - text revealed in the rain, e.g. `message=WAKE+UP+NEO` or `message={time}`
- `seed` - random seed for reproducible rain

## Running

```bash
./zig-out/bin/neo-zig
```

### Options

```bash
# Colors
./zig-out/bin/neo-zig --color=green     # Default
./zig-out/bin/neo-zig --color=green2
./zig-out/bin/neo-zig --color=green3
./zig-out/bin/neo-zig --color=gold
./zig-out/bin/neo-zig --color=red
./zig-out/bin/neo-zig --color=blue
./zig-out/bin/neo-zig --color=cyan
./zig-out/bin/neo-zig --color=yellow
./zig-out/bin/neo-zig --color=orange
./zig-out/bin/neo-zig --color=purple
./zig-out/bin/neo-zig --color=pink
./zig-out/bin/neo-zig --color=pink2
./zig-out/bin/neo-zig --color=gray
./zig-out/bin/neo-zig --color=rainbow
./zig-out/bin/neo-zig --color=vaporwave
./zig-out/bin/neo-zig --color=custom    # Your own colors, see "Custom color" below

# Character sets
./zig-out/bin/neo-zig --charset=mix        # Default: Japanese 60%, Cyrillic 20%, Braille 12%, ASCII 8%
./zig-out/bin/neo-zig --charset=katakana
./zig-out/bin/neo-zig --charset=ascii
./zig-out/bin/neo-zig --charset=extended
./zig-out/bin/neo-zig --charset=english
./zig-out/bin/neo-zig --charset=digits
./zig-out/bin/neo-zig --charset=punc
./zig-out/bin/neo-zig --charset=cyrillic
./zig-out/bin/neo-zig --charset=greek
./zig-out/bin/neo-zig --charset=arabic
./zig-out/bin/neo-zig --charset=hebrew
./zig-out/bin/neo-zig --charset=devanagari
./zig-out/bin/neo-zig --charset=binary
./zig-out/bin/neo-zig --charset=hex
./zig-out/bin/neo-zig --charset=braille
./zig-out/bin/neo-zig --charset=runic

# Speed (1-100, default 20)
./zig-out/bin/neo-zig -S=10    # Slower
./zig-out/bin/neo-zig -S=50    # Faster

# Async mode (varying speeds per column)
./zig-out/bin/neo-zig --async

# Reveal a message in the rain (press Enter while running to edit it)
./zig-out/bin/neo-zig --message="WAKE UP NEO"

# Ticking clock and date in the rain (local time)
./zig-out/bin/neo-zig --message="{time}"
./zig-out/bin/neo-zig --message="{time:HH:mm} {date:DD.MM.YYYY}"   # codes: YYYY MM DD HH mm ss

# Countdown to the next 18:00 (rests at 00:00:00 for a minute, then aims for the next day)
./zig-out/bin/neo-zig --message="{until:18:00}"

# Benchmark mode (run for N seconds and show performance stats)
./zig-out/bin/neo-zig --benchmark=5
./zig-out/bin/neo-zig --benchmark=10 --seed=42

# Disable glitch animation
./zig-out/bin/neo-zig --no-glitch

# Limit droplets per column
./zig-out/bin/neo-zig --droplets=2

# Fewer frames or lighter shading for a slow terminal. Both are auto by default:
# 60 frames a second and full detail, and while the terminal is behind, first
# 30 and 20 frames, then less detail
./zig-out/bin/neo-zig --fps=30
./zig-out/bin/neo-zig --detail=low

# Thinner rain, which is also less work for the terminal
./zig-out/bin/neo-zig --density=0.5

# Combine options
./zig-out/bin/neo-zig --color=gold --charset=katakana --async -S=30
```

### Custom color

The `custom` color (`--color=custom`, or press `c` until it comes up) is yours to define. Its colors are in a settings file that neo-zig writes on the first run:

- Linux and macOS: `~/.config/neo-zig/config.toml` (or under `$XDG_CONFIG_HOME`)
- Windows: `%APPDATA%\neo-zig\config.toml`

```toml
[custom]
colors = ["#0b3d2e", "#0f5f45", "#128a5f", "#16b078", "#19d38f", "#4be9ae", "#7dffcf", "#ffffff"]
message = "#ffd166"
```

- `colors` - the rain, from the dim tail to the bright head, 2 to 16 colors. Repeat a color to make it cover more of the trail.
- `message` - the letters of a message, or `"gradient"` to shade them like the rain.

The file is [TOML](https://toml.io); colors are hex strings, `"#rrggbb"`. Changes apply the next time neo-zig starts; delete the file to get the defaults back. `neo-zig --help` prints where the file is.

The browser version has no settings file: it shows the same default colors, and takes its own from the `colors` and `message-color` URL parameters.

### Controls

- `q` - Quit (in the browser it pauses instead)
- `ESC` - Same as `q`
- `Space` - Pause/Resume, same as `p`
- `p` - Pause/Resume. While paused, a box in the middle of the screen lists the keys
- `r` - Restart with the original settings (speed, density, colors, charset and message)
- `Enter` - Add or edit the message (`Enter` shows it, `Esc` cancels, empty text removes it)
- `↑` / `↓` - Increase/decrease speed
- `←` / `→` - Cycle through charsets
- `c` / `Shift+C` - Next/previous color
- `+` / `-` - More/less rain (density, 0.1-1.0)
- `d` / `Shift+D` - Next/previous shading detail: auto, full, plain, medium, low, flat (the browser has no auto)
- `f` / `Shift+F` - Next/previous frame rate: auto, 120, 60, 30, 20 (in the browser auto is the display's own rate)

### All Options

```
-h, --help             Show help message
-V, --version          Print version
-S, --speed=NUM        Set scroll speed, 1-100 (default: 20)
-c, --color=COLOR      Set color theme
    --colormode=MODE   Set color mode (0=mono, 16, 256, 32=truecolor)
-m, --message=STR      Reveal a message in the rain
-a, --async            Asynchronous scroll speed per column
    --charset=STR      Set character set
    --benchmark=SECS   Run in benchmark mode for N seconds
    --seed=NUM         Set random seed for reproducible runs
    --no-glitch        Disable glitch animation
    --fps=NUM          Frame rate: auto, or 5-240 (default: auto)
    --detail=LEVEL     Shading detail: auto, full, plain, medium, low, flat (default: auto)
    --density=NUM      How much rain falls, 0.1-1.0 of the usual amount (default: 1.0)
    --droplets=NUM     Set max droplets per column (default: 3)
```

## Shell Completions

Tab completion is available for bash, zsh, and fish.

**bash** — add to `~/.bashrc`:
```bash
source /path/to/neo-zig/completions/neo-zig.bash
```

**zsh** — copy to a directory on your `$fpath`:
```bash
cp completions/neo-zig.zsh /usr/local/share/zsh/site-functions/_neo-zig
```

**fish** — copy to completions directory:
```bash
cp completions/neo-zig.fish ~/.config/fish/completions/
```

## Troubleshooting

**Q:** Characters display as garbage or boxes.
**A:** Your terminal font may not support the selected charset. Try `--charset=ascii` or install a font with broader Unicode support.

**Q:** Colors aren't working.
**A:** Make sure your terminal supports colors. Try `--colormode=16` or `--colormode=0` for monochrome.

**Q:** How do I change the speed?
**A:** Use `-S=<speed>` from 1 to 100 (default 20), where lower values are slower (e.g., `-S=10`), or press `↑` / `↓` while running.

## License

This project is a Zig port of [neo](https://github.com/st3w/neo) by Stewart Reive.

**neo-zig** is provided under the GNU GPL v3. See [doc/COPYING](doc/COPYING) for more details.

## Acknowledgments

- [Stewart Reive](https://github.com/st3w) - Original author of neo
- Chris Allegretta and Abishek V Ashok - CMatrix authors
- Thomas E. Dickey - ncurses maintainer
- Everyone involved in "The Matrix" franchise

## Disclaimer

This project is not affiliated with "The Matrix", Warner Bros. Entertainment Inc., Village Roadshow Pictures, Silver Pictures, nor any of their parent companies, subsidiaries, partners, or affiliates.
