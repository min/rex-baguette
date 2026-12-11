# Architecture

`rex-baguette` splits cleanly into two layers: a **Rex Lua plugin** (`lua/rex-baguette/init.lua`) for workspace orchestration and a **zero-dependency Swift streamer** (`Sources/`) that renders and drives the simulator inside a Rex terminal pane.

## High-Level Flow

```
┌──────────────────────────────────┐
│ Rex Lua Plugin                   │
│ lua/rex-baguette/init.lua        │
│                                  │
│ • Registers 13 rex.action items  │
│ • 4-tier per-session resolver    │
│ • Spawns split / floating pane   │
│ • Remote-aware (rex.exec.session)│
└────────────────┬─────────────────┘
                 │ spawns <repo>/bin/rex-baguette (auto-builds on first run)
                 ▼
┌──────────────────────────────────┐
│ Swift Streamer                   │
│ rex-baguette-stream              │
│                                  │
│ • MJPEGParser (latest-frame-wins)│
│ • ImageIO + Accelerate / vImage   │
│ • RFC 1950 zlib + Kitty APC      │
│ • SGR cell (1006) / pixel (1016) │
│ • In-pane DevicePickerOverlay    │
│ • StatusBarRenderer HUD          │
└────────┬────────────────┬────────┘
         │ stdout (MJPEG) │ stdin (JSONL HID)
         ▼                ▼
┌──────────────────────────────────┐
│ Baguette CLI (macOS host)        │
│ • baguette stream --format mjpeg │
│ • baguette input                 │
│ • baguette boot / orientation    │
│ • baguette describe-ui / heal    │
└──────────────────────────────────┘
```

## Components

### 1. Rex Lua Plugin (`lua/rex-baguette/init.lua`)
- **Amber & `dofile()` compatible**: Resolves its own repository root via `debug.getinfo(1, "S").source` so no install script is required.
- **4-Tier Session Resolution**:
  1. Explicit `udid` / `device` argument (exact UDID, prefix, exact name, or substring).
  2. Sticky session binding stored in `~/.cache/rex-baguette/sessions.json`.
  3. Project `.rex-baguette.json` (walked up from the focused terminal's `pwd`) or exact simulator name match against the Rex session label or project directory basename.
  4. Interactive `rex.ui.pick` Command Palette picker.
- **Remote Host Awareness (`remote = "auto"`)**: Uses `rex.servers()` to detect when the focused session runs on a remote host (e.g., MacBook Pro / iPad connected over Tailscale to a Mac Studio). Remote sessions run `baguette` queries/commands on the host via `rex.exec.session` and stream inline Kitty graphics over Rex's PTY/WebSocket pipeline.

### 2. Self-Bootstrapping Launcher (`bin/rex-baguette`)
- Checks whether `.build/release/rex-baguette-stream` exists and is newer than `Package.swift` and `Sources/`.
- If a build is needed (first run or after `git pull` / `amber_update`), emits a Rex Program Status Protocol spinner (`OSC 7501`), runs `swift build -c release`, and `exec`s the compiled binary.

### 3. Swift Core Library (`Sources/RexBaguetteCore/`)
- **`MJPEGParser`**: Incremental multipart/x-mixed-replace parser reading `Content-Length` parts from `baguette stream --format mjpeg`.
- **`ViewportLayout`**: Computes centered aspect-fit placement inside the terminal pane (reserving 1 bottom row for the HUD), caps default display size to `1.5×` logical device points (`--max-scale`), and maps both SGR cell (`1006`) and SGR-Pixels (`1016`) mouse events to Baguette device points with automatic top/bottom system edge detection (`edge: "top" | "bottom"`).
- **`KittyGraphicsEncoder`**: Decodes JPEGs with Apple `ImageIO`, downsamples large sources with ImageIO and uses Accelerate vImage for scaling and RGB24 conversion, compresses via system `libz` (`compress2` RFC 1950 `Z_BEST_SPEED` for Kitty `f=24,o=z`), and emits 4096-byte base64 APC chunks wrapped in DEC 2026 synchronized output (`\x1b[?2026h`…`\x1b[?2026l`) using fixed image/placement IDs (`i=1,p=1,C=1,q=2`) for flicker-free atomic replacement.
- **`TerminalInputParser`**: Stateful parser for UTF-8 keys, CSI/SS3 sequences, SGR mouse press/drag/release/scroll, DECRQM `1016` pixel-mouse probes, and CSI `14t` pixel size responses. Maps Type Mode keystrokes to Baguette `key` (W3C codes), `type` (ASCII), and `paste` (Unicode).
- **`BaguetteBridge`**: Manages long-lived `baguette stream` (including runtime stdin `set_fps`/`set_scale`/`snapshot` retuning and automatic `baguette screenshot` fallback if streaming fails on startup) and a persistent `baguette input` process (surfacing `{"ok":false}` and Xcode 27 Device Hub warnings to the HUD).
- **`DevicePickerOverlay` & `SessionStore`**: Renders an interactive in-pane simulator switcher (keyboard filter + mouse/iPad touch) and synchronizes per-session bindings with `~/.cache/rex-baguette/sessions.json`.
- **`StatusBarRenderer`**: Renders the single-row bottom HUD (`TOUCH`/`TYPE` badge, clickable device switcher `Name ▾`, active FPS / idle indicator, zoom buttons `[-]` `[1.5x]` `[+]`, and hardware buttons).

### 4. Frame scheduling

The stream callback replaces one pending JPEG under a lock. The input queue snapshots layout settings, then dispatches decoding, resizing, compression and Kitty encoding to a serial worker. A single writer orders all terminal output. Its completion schedules the next pending frame. Only one frame can be encoding or writing at a time.

Device generations reject late frames after a switch. Redraw versions invalidate unfinished encodes when the picker, zoom or geometry changes. The renderer skips byte-identical JPEGs before decode and unchanged RGB pixels before compression. Optional band mode assigns each group of terminal rows a stable image ID and updates changed groups together under one synchronized output sequence.

Frame pacing measures encode time plus time waiting for the terminal write to finish. Five consecutive overruns lower the target one step. Thirty consecutive frames with spare capacity restore one step. This local measurement cannot detect delays buffered downstream by the Rex client or network.
