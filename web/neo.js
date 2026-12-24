"use strict";

// Key codes shared with src/wasm_main.zig
const KEY = { UP: 0x101, DOWN: 0x102, RIGHT: 0x103, LEFT: 0x104, ESC: 27 };

// Mirrors types.Color enum order
const COLOR_IDS = {
  green: 1, green2: 2, green3: 3, yellow: 4, orange: 5, red: 6, blue: 7,
  cyan: 8, gold: 9, rainbow: 10, purple: 11, pink: 12, pink2: 13,
  vaporwave: 14, gray: 15, custom: 16,
};

// Mirrors detail.Detail enum order
const DETAIL_IDS = { full: 0, plain: 1, medium: 2, low: 3, flat: 4 };

// Mirrors types.Charset enum values
const CHARSET_IDS = {
  english: 0x1, digits: 0x2, punc: 0x4, ascii: 0x7, extended: 0xE,
  katakana: 0x8, greek: 0x10, cyrillic: 0x20, arabic: 0x40, hebrew: 0x80,
  binary: 0x100, hex: 0x200, devanagari: 0x400, braille: 0x800,
  runic: 0x1000, mix: 0x2000,
};

const FONT = 'Menlo, Monaco, Consolas, "Courier New", monospace';
const FONT_PX = 18;

const canvas = document.getElementById("screen");
const ctx = canvas.getContext("2d");
const notification = document.getElementById("notification");
const editor = document.getElementById("editor");
const editorInput = document.getElementById("editor-input");
const keys = document.getElementById("keys");

let wasm = null;
// Cell size in whole device pixels, so neighboring cells never share a pixel
let cellW = 0;
let cellH = 0;
let fontPx = FONT_PX;
let cols = 0;
let lines = 0;
let notifyTimer = 0;
// Frames a second, 0 for every frame the display shows
let fpsCap = 0;
let lastFrame = -Infinity;

// Glyphs are drawn once into cell-sized atlas tiles and copied from there. Tiles
// clip glyphs wider than a cell (common with fallback fonts), which would
// otherwise leave slivers in neighboring cells that are never erased.
// The atlas must hold every character of a charset in every style (about 30 per
// color), or it is refilled over and over: braille, the largest, needs 7680.
const ATLAS_COLS = 128;
const ATLAS_ROWS = 64;
const atlas = document.createElement("canvas");
const atlasCtx = atlas.getContext("2d");
const tiles = new Map();
let message = "";
let startupMessage = "";

async function main() {
  let instance;
  try {
    ({ instance } = await WebAssembly.instantiateStreaming(fetch("neo.wasm"), {}));
  } catch (err) {
    const el = document.getElementById("error");
    el.textContent = location.protocol === "file:"
      ? "Serve this directory over HTTP, e.g.: python3 -m http.server -d zig-out/web"
      : "Failed to load neo.wasm: " + err.message;
    el.style.display = "block";
    return;
  }
  wasm = instance.exports;

  const params = new URLSearchParams(location.search);
  // The custom color's own colors: ?colors=0b3d2e,19d38f,ffffff&message-color=ffd166
  const customColors = (params.get("colors") ?? "").split(",").map(parseHex);
  const hasCustom = customColors.length >= 2 && customColors.length <= 16 && !customColors.includes(null);
  const colorId = COLOR_IDS[params.get("color")] ?? (hasCustom ? COLOR_IDS.custom : COLOR_IDS.green);
  const charsetId = CHARSET_IDS[params.get("charset")] ?? CHARSET_IDS.mix;
  const speed = parseFloat(params.get("speed")) || 20;
  let seed = new Uint32Array(2);
  if (params.has("seed")) {
    const n = BigInt(params.get("seed"));
    seed[0] = Number(n & 0xFFFFFFFFn);
    seed[1] = Number((n >> 32n) & 0xFFFFFFFFn);
  } else {
    crypto.getRandomValues(seed);
  }

  wasm.neoInit(seed[0], seed[1], colorId, charsetId, speed);
  // Anything that is not a number leaves the usual amount of rain
  const density = parseFloat(params.get("density"));
  if (density > 0) wasm.neoSetDensity(density);
  wasm.neoSetDetail(DETAIL_IDS[params.get("detail")] ?? DETAIL_IDS.full);
  // "auto" and anything that is not a number leave the display's own rate
  wasm.neoSetFps(parseInt(params.get("fps"), 10) || 0);
  fpsCap = wasm.neoFps();
  if (hasCustom) {
    wasm.neoCustomClear();
    for (const rgb of customColors) wasm.neoCustomAdd(rgb);
  }
  const letters = params.get("message-color");
  if (letters === "gradient") wasm.neoCustomMessage(-1);
  else if (parseHex(letters ?? "") !== null) wasm.neoCustomMessage(parseHex(letters));
  syncLocalTime();
  if (params.has("message")) {
    message = startupMessage = params.get("message");
    wasm.neoSetMessage(writeMessage(message));
  }
  resize();

  window.addEventListener("resize", resize);
  window.addEventListener("keydown", onKey);
  editor.addEventListener("submit", (e) => { e.preventDefault(); closeEditor(true); });
  editorInput.addEventListener("keydown", (e) => {
    if (e.key !== "Escape") return;
    e.stopPropagation(); // or the same key press would reach onKey and pause
    closeEditor(false);
  });
  editorInput.addEventListener("blur", () => closeEditor(false));
  notify(" Space: pause and list the keys ", 6000);
  watchForChanges();
  requestAnimationFrame(loop);
}

// Dev auto-reload: only active on localhost so deployed copies don't poll.
function watchForChanges() {
  if (location.hostname !== "localhost" && location.hostname !== "127.0.0.1") return;
  const files = ["neo.wasm", "neo.js", "index.html"];
  let stamp = null;
  setInterval(async () => {
    try {
      const parts = await Promise.all(files.map(async (f) => {
        const res = await fetch(f, { method: "HEAD", cache: "no-store" });
        return res.headers.get("last-modified") + "|" + res.headers.get("content-length");
      }));
      const cur = parts.join(";");
      if (stamp === null) stamp = cur;
      else if (cur !== stamp) location.reload();
    } catch {
      // Server briefly down mid-rebuild; retry on the next tick.
    }
  }, 1000);
}

// "rrggbb", with or without a leading #, as a number; null if it is not a color
function parseHex(text) {
  const match = /^#?([0-9a-f]{6})$/i.exec(text.trim());
  return match ? parseInt(match[1], 16) : null;
}

function resize() {
  const dpr = window.devicePixelRatio || 1;
  canvas.width = Math.floor(innerWidth * dpr);
  canvas.height = Math.floor(innerHeight * dpr);
  canvas.style.width = canvas.width / dpr + "px";
  canvas.style.height = canvas.height / dpr + "px";
  fontPx = FONT_PX * dpr;
  ctx.font = fontPx + "px " + FONT;
  cellW = Math.ceil(Math.max(ctx.measureText("M").width, ctx.measureText("ｱ").width));
  cellH = Math.round(fontPx * 1.2);
  atlas.width = ATLAS_COLS * cellW;
  atlas.height = ATLAS_ROWS * cellH;
  tiles.clear();
  cols = Math.max(8, Math.floor(canvas.width / cellW));
  lines = Math.max(4, Math.floor(canvas.height / cellH));
  wasm.neoReset(lines, cols, performance.now());
  syncHudColor();
  ctx.fillStyle = "#000";
  ctx.fillRect(0, 0, canvas.width, canvas.height);
}

// The notices and the message box are HTML, colored to match the rain
function syncHudColor() {
  const hex = wasm.neoHudColor().toString(16).padStart(6, "0");
  document.documentElement.style.setProperty("--hud", "#" + hex);
}

function syncLocalTime() {
  const now = new Date();
  wasm.neoSetLocalTime(Math.floor(now.getTime() / 1000) - now.getTimezoneOffset() * 60);
}

function loop(now) {
  requestAnimationFrame(loop);
  // Display frames come a little early or late: the millisecond of slack
  // keeps 30 a second on a 60 Hz display at every other frame
  if (fpsCap > 0 && now - lastFrame < 1000 / fpsCap - 1) return;
  lastFrame = now;
  syncLocalTime();
  const words = wasm.neoFrame(now);
  if (wasm.neoClearRequested()) {
    ctx.fillStyle = "#000";
    ctx.fillRect(0, 0, canvas.width, canvas.height);
  }
  if (words === 0) return;

  const ops = new Uint32Array(wasm.memory.buffer, wasm.neoOpsPtr(), words);
  ctx.fillStyle = "#000";
  for (let i = 0; i < words; i += 3) {
    const y = ops[i] >>> 16;
    const x = ops[i] & 0xFFFF;
    const cp = ops[i + 1];
    const style = ops[i + 2];
    const px = x * cellW;
    const py = y * cellH;

    if (cp === 32 || cp === 0) {
      ctx.fillRect(px, py, cellW, cellH);
      continue;
    }
    const tile = glyphTile(cp, style);
    ctx.drawImage(atlas, tile.x, tile.y, cellW, cellH, px, py, cellW, cellH);
  }
}

function glyphTile(cp, style) {
  const key = style * 0x200000 + cp; // code points need 21 bits
  let tile = tiles.get(key);
  if (tile) return tile;

  if (tiles.size >= ATLAS_COLS * ATLAS_ROWS) tiles.clear();
  const n = tiles.size;
  tile = { x: (n % ATLAS_COLS) * cellW, y: Math.floor(n / ATLAS_COLS) * cellH };
  tiles.set(key, tile);

  atlasCtx.save();
  atlasCtx.beginPath();
  atlasCtx.rect(tile.x, tile.y, cellW, cellH);
  atlasCtx.clip();
  atlasCtx.fillStyle = "#000";
  atlasCtx.fillRect(tile.x, tile.y, cellW, cellH);
  atlasCtx.font = (style & 1 ? "bold " : "") + fontPx + "px " + FONT;
  atlasCtx.textAlign = "center";
  atlasCtx.textBaseline = "middle";
  atlasCtx.fillStyle = "#" + ((style >>> 8) & 0xFFFFFF).toString(16).padStart(6, "0");
  atlasCtx.fillText(String.fromCodePoint(cp), tile.x + cellW / 2, tile.y + cellH / 2);
  atlasCtx.restore();
  return tile;
}

// Copies text into wasm memory and returns its length in bytes
function writeMessage(text) {
  const buf = new Uint8Array(wasm.memory.buffer, wasm.neoMessageBuf(), wasm.neoMessageBufLen());
  return new TextEncoder().encodeInto(text, buf).written;
}

function openEditor() {
  editorInput.value = message;
  editor.style.display = "block";
  syncKeys();
  editorInput.focus();
  editorInput.select();
}

function closeEditor(save) {
  if (editor.style.display !== "block") return;
  editor.style.display = "none"; // before blur, whose handler calls this again
  editorInput.blur();
  if (save) {
    message = editorInput.value;
    wasm.neoShowMessage(writeMessage(message), performance.now()); // ends a pause
    hideNotification();
  }
  syncKeys();
}

// The list of keys is up while the rain is paused, unless the message box is
function syncKeys() {
  const show = wasm.neoPaused() && editor.style.display !== "block";
  keys.style.display = show ? "block" : "none";
}

function onKey(e) {
  if (editor.style.display === "block") return;
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  if (e.key === "Enter") {
    e.preventDefault(); // or the same key press would submit the form
    openEditor();
    return;
  }
  let code = null;
  switch (e.key) {
    case "ArrowUp": code = KEY.UP; break;
    case "ArrowDown": code = KEY.DOWN; break;
    case "ArrowLeft": code = KEY.LEFT; break;
    case "ArrowRight": code = KEY.RIGHT; break;
    case "Escape": code = KEY.ESC; break;
    default:
      if (e.key.length === 1) code = e.key.codePointAt(0);
  }
  if (code === null) return;

  const result = wasm.neoOnKey(code, performance.now());
  switch (result) {
    case 1:
      hideNotification(); // the list of keys says how to resume
      break;
    case 2: // restarted with the settings from the URL
      message = startupMessage;
      hideNotification();
      break;
    case 3: notify(" Speed: " + Math.round(wasm.neoSpeed()) + " "); break;
    case 4: notify(" Charset: " + wasmString(wasm.neoCharsetNamePtr(), wasm.neoCharsetNameLen()) + " "); break;
    case 5: notify(" Color: " + wasmString(wasm.neoColorNamePtr(), wasm.neoColorNameLen()) + " "); break;
    case 6: notify(" Detail: " + wasmString(wasm.neoDetailNamePtr(), wasm.neoDetailNameLen()) + " "); break;
    case 7: notify(" Frame rate: " + (wasm.neoFps() || "auto") + " "); break;
    case 8: notify(" Density: " + wasm.neoDensity().toFixed(1) + " "); break;
  }
  syncKeys();
  fpsCap = wasm.neoFps(); // `f` changes it, `r` restores it
  if (result === 0) return;
  e.preventDefault();
  syncHudColor();
}

function wasmString(ptr, len) {
  return new TextDecoder().decode(new Uint8Array(wasm.memory.buffer, ptr, len));
}

function notify(text, timeoutMs = 5000) {
  notification.textContent = text;
  notification.style.display = "block";
  clearTimeout(notifyTimer);
  if (timeoutMs > 0) notifyTimer = setTimeout(hideNotification, timeoutMs);
}

function hideNotification() {
  notification.style.display = "none";
}

main();
