<p align="center">
  <img src="assets/logo.png" alt="rex-baguette logo" width="160">
</p>

<h1 align="center">rex-baguette</h1>

<p align="center">
  Your <a href="https://github.com/tddworks/baguette">Baguette</a> iOS simulator, live in a <a href="https://www.superlogical.com/rex">Rex</a> pane next to your code and terminals.
</p>

`rex-baguette` pairs a Rex Lua plugin with a zero-dependency native Swift streamer that renders live simulator frames directly inside Rex using the **Kitty Graphics Protocol** (native in Rex's `libghostty` renderer)—locally or remotely over Tailscale (including Rex for Mac and Rex for iPad).

## Features

- **Zero manual build step**: Install via [Amber](https://github.com/rawnly/amber) or `git clone` + `dofile()`. On first launch, `bin/rex-baguette` compiles the Swift streamer automatically (~4s, with a Rex tab spinner) and caches it.
- **Sharp, flicker-free streaming**: Decodes `baguette stream --format mjpeg` via ImageIO and scales frames with Accelerate, transmits RFC 1950 `zlib`-compressed RGB24 frames (`f=24,o=z`) using DEC 2026 synchronized output + atomic in-place Kitty replacement, and automatically matches 1:1 Retina pixels at `1.5×`.
- **Interactive touch, gestures & resizing**: Click to tap, drag to swipe, scroll wheel forwarding, automatic top/bottom system edge detection (Home Bar & Notification Center), and live zoom controls (`[-]` `[1.5x]` `[+]` / `[` `]` `0`) that retune `baguette stream` resolution on the fly.
- **Keyboard forwarding & clipboard paste**: Toggle **Type Mode** (`i` / `Enter` / `Ctrl+K` / `[i:Type]`) to forward ASCII keys, special keys, and Unicode text directly to the simulator, or press `p` to paste your macOS clipboard.
- **Hardware buttons & rotation**: Single-key shortcuts, clickable bottom HUD toolbar buttons, and Rex Command Palette actions for Home, App Switcher, Lock, Rotate, Volume, Action Button, Software Keyboard, Notification Center, and Xcode 27 input healing (`baguette heal`).
- **Per-session simulator binding & in-pane switcher**: Each Rex session remembers its simulator (`~/.cache/rex-baguette/sessions.json`), auto-matches `.rex-baguette.json` or session/folder names, and lets you hot-swap simulators right inside the pane by clicking/tapping the device name (`iPhone 17 Pro ▾`) or pressing `d` / `Ctrl+P`.
- **Remote Rex support**: Drive simulators running on a remote Mac host from your MacBook Pro or iPad over Tailscale (`rex.exec.session` + inline Kitty graphics).

## Requirements

- macOS 13+ with Xcode / Swift toolchain
- [Rex](https://www.superlogical.com/rex)
- [Baguette](https://github.com/tddworks/baguette) (`brew install baguette`; **`0.5.9+`** recommended for Xcode 27)

## Install

### With [Amber](https://github.com/rawnly/amber) *(Recommended)*

Add `rex-baguette` to your plugins in `~/.config/rex/init.lua`:

```lua
amber.setup({
  plugins = {
    {
      "min/rex-baguette",
      opts = {
        keys = {
          stream       = "alt+cmd+s",
          toggle_float = "alt+cmd+f",
          pick         = "alt+cmd+p",
          button       = "alt+cmd+h",
          rotate       = "alt+cmd+r",
        },
      },
    },
  },
})
```

Then run:

```bash
rex do amber_install
rex config reload
```

### Without Amber (`git clone` + `dofile`)

```bash
git clone https://github.com/min/rex-baguette ~/.local/share/rex-baguette
```

Add to `~/.config/rex/init.lua`:

```lua
dofile(os.getenv("HOME") .. "/.local/share/rex-baguette/lua/rex-baguette/init.lua").setup({
  keys = {
    stream       = "alt+cmd+s",
    toggle_float = "alt+cmd+f",
    button       = "alt+cmd+h",
    rotate       = "alt+cmd+r",
  },
})
```

Then run `rex config reload`. The first time you open a simulator pane, the Swift binary builds automatically.

## Per-Session Simulator Selection

Each Rex session resolves its simulator in order:

1. **Explicit argument**: `udid=...` or `device="my-ios-app"` (matches UDID, prefix, exact name, or substring).
2. **Sticky session binding**: Saved per `session_id` in `~/.cache/rex-baguette/sessions.json` (kept in sync when switching in-pane or via `baguette_pick_device`).
3. **Project / session auto-match**:
   - `.rex-baguette.json` in the focused terminal's directory (or up to 4 parent directories):
     ```json
     { "device": "iPhone 17 Pro" }
     ```
     *(or `{ "udid": "..." }`)*
   - Exact simulator name match against your Rex **session label** or focused **project folder name**.
4. **Interactive picker**: Opens Rex's Command Palette (`rex.ui.pick`), booted simulators first.

You can switch a pane's simulator at any time without closing the split by clicking/tapping the device name (**`iPhone 17 Pro ▾`**) on the bottom HUD bar or pressing **`d`** / **`Ctrl+P`**.

## Rex Command Palette Actions

Open the Rex Command Palette and search `Baguette`:

| Action | Description |
| --- | --- |
| `baguette_stream` | Stream this session's simulator (or pick one) in a split pane |
| `baguette_browser` | Open the selected simulator in the client browser using an existing `baguette serve` instance |
| `baguette_stream_float` | Stream this session's simulator (or pick one) in a floating overlay |
| `baguette_pick_device` | Bind this Rex session to a simulator and hot-swap any open simulator pane |
| `baguette_toggle_float` | Minimize/restore the active floating simulator (or launch one) |
| `baguette_resize_float` | Resize an open floating simulator (`small`, `medium`, `large`, `wide`) |
| `baguette_boot` | Boot a shutdown simulator headlessly |
| `baguette_shutdown` | Shut down a running simulator |
| `baguette_button` | Press a hardware button on this session's simulator |
| `baguette_rotate` | Change this session's simulator orientation |
| `baguette_type` | Prompt for text in Rex and paste it into this session's simulator |
| `baguette_screenshot` | Save a JPEG screenshot of this session's simulator |
| `baguette_heal` | Reclaim touch input from Xcode 27 Device Hub (restarts SpringBoard) |

Bind any action via `keys = { <short_name> = "<key>" }` (`stream`, `stream_float`, `browser`, `toggle_float` / `toggle`, `pick` / `devices`, `resize_float`, `boot`, `shutdown`, `button`, `rotate`, `type`, `screenshot`, `heal`), or set `bindings = true` for defaults (`alt+cmd+s`, `alt+cmd+f`, `alt+cmd+h`, `alt+cmd+r`).

## In-Pane Controls

### Touch Mode *(default)*

- **Left-click / Tap**: Touch (`touch1-down` + `touch1-up`)
- **Click & drag**: Live swipe (`touch1-down` / `touch1-move` / `touch1-up`; top/bottom edges auto-detected for Notification Center & Home Bar)
- **Mouse wheel**: Scroll
- **HUD toolbar clicks/taps**:
  - `Device Name ▾` — Open in-pane simulator switcher
  - `[-]` / `[1.5x]` / `[+]` — Zoom out (`-0.25×`), toggle `Fit` ↔ `1.5×`, zoom in (`+0.25×`)
  - `[h:Home]` `[s:App]` `[l:Lock]` `[r:Rot]` `[i:Type]` `[p:Paste]`
- **Keyboard shortcuts**:
  - `d` / `Ctrl+P` — Switch simulator
  - `[` / `]` / `0` — Zoom out / Zoom in / Toggle `Fit` ↔ `1.5×`
  - `h` Home · `s` App Switcher · `l` Lock · `r` Rotate · `k` Software Keyboard · `+`/`-` Volume · `a` Action · `n` Notification Center
  - `i` / `t` / `Enter` / `Ctrl+K` — Enter **Type Mode**
  - `p` — Paste macOS clipboard into simulator
  - `f` — Cycle target FPS (`15` / `30` / `60`) live
  - `?` — Toggle shortcut help bar
  - `q` / `Ctrl+C` — Quit and close pane

### Type Mode

In terminals that support bracketed paste, terminal pastes up to 1 MiB are sent as text only in Type Mode. Touch Mode and the device picker ignore them. In other terminals, pasted text can trigger shortcuts. Use the **p** shortcut in Touch Mode to paste the host clipboard. Switching simulators discards any pending clipboard result for the previous device.

- Forwards printable ASCII, special keys (`Enter`, `Backspace`, `Tab`, `Shift+Tab`, arrows, `Delete`, `Home`/`End`), and Unicode directly to the simulator.
- `Ctrl+<letter>` is sent as `Cmd+<letter>` (e.g. `Ctrl+A` → Select All, `Ctrl+V` → Paste), except for the keys the pane keeps for itself — `Ctrl+C` (quit), `Ctrl+K` (leave Type Mode), `Ctrl+P` (switch simulator) — and `Ctrl+H`/`I`/`J`/`M`, which terminals deliver as Backspace/Tab/Enter.
- Press `Esc` or `Ctrl+K` (or click `[Esc:Touch]`) to return to Touch Mode.

## Configuration Options

```lua
{
  baguette_bin    = nil,                        -- auto-detected locally; "baguette" on remote hosts
  streamer_bin    = nil,                        -- defaults to <repo>/bin/rex-baguette (auto-builds)
  device_set      = nil,                        -- optional custom CoreSimulator device-set path
  device          = nil,                        -- optional default simulator name or UDID
  remote          = "auto",                     -- "auto" | true | false (uses rex.exec.session remotely)
  adaptive        = true,                       -- lower FPS and output resolution under sustained load
  bands           = false,                      -- experimental partial updates for zlib and raw
  browser_port    = 8421,                       -- existing loopback server for baguette_browser
  fps             = 30,                         -- 1..120
  quality         = 0.85,                       -- JPEG quality (0.0..1.0)
  scale           = 2,                          -- baguette downscale divisor (1 = native, 2 = half)
  max_scale       = 1.5,                        -- max displayed multiplier of logical points (0 = fill pane)
  codec           = "zlib",                     -- "zlib" | "raw" | "png"
  mouse           = "auto",                     -- "auto" | "pixel" | "cell"
  split_direction = "horizontal",               -- "horizontal" | "vertical"
  split_side      = "after",                    -- "after" | "before"
  split_ratio     = 0.68,                       -- existing pane ratio (sim gets 1 - ratio)
  float_bounds    = { 0.66, 0.04, 0.32, 0.92 }, -- { x, y, w, h } fractions
  keys            = {},                         -- e.g. { stream = "alt+cmd+s", toggle = "alt+cmd+f" }
}
```

## Streaming performance

The streamer skips identical JPEGs and keeps only the latest waiting frame. Encoding and terminal writes run separately from keyboard and mouse handling. The HUD counts new frames submitted for display, so a static screen can show **idle** while the stream is connected.

- **Adaptive mode** treats your FPS setting as a ceiling. When encoding and terminal writes repeatedly exceed the frame budget, the streamer lowers the requested FPS, then reduces output resolution while preserving pane size and touch coordinates. It steps back up after sustained headroom. Use `adaptive = false` or `--no-adaptive` to disable this.
- **Partial updates** are useful when most of the screen stays still, such as typing into a form. Set `bands = true` or pass `--bands` to split raw or zlib frames into up to eight horizontal images and resend only changed bands. PNG always uses full frames. Leave this off if you see seams or if most of the screen changes on every frame.

## Remote Rex & iPad Tips

- **Remote Mac → Mac host**: Rex for Mac loads Command Palette actions and keybindings from the **client Mac's** `~/.config/rex/init.lua`. Install `rex-baguette` on both the host Mac (where simulators run) and the client Mac. With `remote = "auto"`, the client plugin automatically runs `baguette` on the session host via `rex.exec.session` and streams Kitty graphics over Tailscale/SSH.
- **Clipboard and bindings live on the host**: In a remote session the streamer runs on the host Mac, so `p` pastes the **host's** clipboard (use `baguette_type` to send text from the client), and a simulator picked with the in-pane switcher is remembered in the host's `sessions.json`. Use `baguette_pick_device` when you want the client to remember the choice.
- **Paths on the host**: `~/` in `baguette_bin`, `streamer_bin`, `device_set`, and screenshot paths is expanded on the host, not the client.
- **Rex for iPad**: To prevent taps on the simulator pane from popping open the iPad on-screen keyboard, enable **Settings → Keyboard → Open Keyboard Manually** in Rex for iPad.
- **Optional browser view** — Start `baguette serve --host 127.0.0.1` on the simulator host, then run `rex do baguette_browser` to open the selected device in your browser. The action uses `rex open` in remote sessions. The server stays under your control. Stop it with Ctrl+C when finished. Forwarding the page alone does not guarantee WebRTC media connectivity. The in-pane streamer needs no HTTP server.

## Standalone CLI

You can run the streamer directly inside any Kitty-graphics terminal:

```bash
./bin/rex-baguette --udid <SIMULATOR_UDID> --name "iPhone 17 Pro"
```

Run `./bin/rex-baguette --help` to see all options (`--fps`, `--quality`, `--scale`, `--max-scale`, `--max-dim`, `--quantize`, `--codec`, `--mouse`, `--boot`, `--session-id`).

## Troubleshooting

- **Touches/swipes do nothing on Xcode 27**: Xcode 27's Device Hub can shadow simulator input even while `baguette` reports `ok`. Run `rex do baguette_heal` (or `baguette heal --udid <UDID>`) to reclaim the input surface.
- **`SimulatorKit load failed` / screenshot fallback**: Upgrade Baguette (`brew upgrade baguette` to `0.5.9+`) for Xcode 27 `SharedFrameworks/SimulatorKit.framework` support.
- **Command Palette picker doesn't open**: `rex.ui.pick` requires Rex Control API revision 17+. Restart your Rex server if it is still running an older preview build; in the meantime, use the in-pane switcher (`d` / `Ctrl+P` / tap the device name).

## Development

```bash
make build    # release build
make test     # Swift unit tests
make format   # swiftlint --fix + swiftformat
make lint     # swiftformat --lint + swiftlint --strict + shellcheck
make check    # lint + test
```

`make lint` needs [SwiftFormat](https://github.com/nicklockwood/SwiftFormat), [SwiftLint](https://github.com/realm/SwiftLint), and [ShellCheck](https://www.shellcheck.net) (`brew install swiftformat swiftlint shellcheck`). CI runs `make check` on every push and pull request.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for implementation details.

## License

[MIT](LICENSE)

rex-baguette is an independent community project. It is not affiliated with or endorsed by the makers of Rex or Baguette.
