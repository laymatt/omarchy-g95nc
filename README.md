# Odyssey G95NC

Omarchy 4 bar plugin for the **Samsung 57-inch Odyssey Neo G9** (`G95NC` / `LS57CG952NNXZA`). It switches PBP/PIP/3PBP layouts, per-pane inputs, PBP audio, single-source input, and rear Core Lighting+ over DDC/CI (`ddcutil`).

The bar icon shows the current mode (Single / 2PBP / 3PBP / PIP). Click it for a popover with **Layouts & Inputs** and **Core Lighting**. The same `bin/g95nc-ctl` helper is what Hyprland keybinds should call.

## Prerequisites

- Omarchy 4 (Quattro) with the Quickshell `omarchy-shell`
- [`ddcutil`](https://www.ddcutil.com/)
- `i2c-dev` kernel module (`sudo modprobe i2c-dev`)
- Your user in the `i2c` group (`sudo usermod -aG i2c $USER`, then log out and back in)
- Samsung firmware **M-C9557GGPA-1009.2** or newer. Older firmware (1007.0 / 1008.2) rejects VCP `0xE2` / `0xE3`. The 1009.2 image is published on Samsung's Korean support site and works on US `LS57CG952NNXZA` units.

DDC/CI must be enabled in the monitor OSD.

## Install

```bash
omarchy plugin add https://github.com/laymatt/omarchy-g95nc.git --enable
```

`--enable` places the widget on the bar (default section: right). The plugin id is `laymatt.g95nc`.

## Features

**Layouts & Inputs**

- Single source, 2-way PBP (50/50 / 21:9 / uneven / last used), 3PBP (square, 50/25/25, 25/50/25, 25/25/50), and PIP
- Per-pane input: HDMI 1 / 2 / 3 and DisplayPort
- Single-source input switching
- PBP audio source (left / middle / right pane)

**Core Lighting+**

- Off / Manual
- Effects: Aurora, Aurora Rotation, Comet, Static, Rainbow, Breathing
- Color index 0–51 with presets and a slider

**Diagnostics**

The popover reports missing `ddcutil`, `/dev/i2c-*` permission problems, a missing G95NC, and firmware below 1009.2. You can type a bus override if auto-detect misses the panel. After the first successful detect, the I2C bus is cached so later clicks skip `ddcutil detect`. Status polling runs at the configured interval while the popover is open and slows to about 50 seconds while it is closed. Picking a lighting color on Aurora, Aurora Rotation, or Rainbow switches the effect to Static first. CoreSync stays read-only.

US units ignore a direct jump into a specific 2-way split unless the panel is already in 2-way PBP, so the controller sends `0x01` first, then `0x03` / `0x04` / `0x05`. That includes Single, PIP, 3PBP, and unknown starting layouts. Layout `0x02` is rejected: it blanks the screen on `LS57CG952NNXZA`.

`g95nc-ctl` holds an exclusive lock for the whole invocation so Hyprland keybinds and the bar plugin never interleave DDC/CI writes. The lock wait is bounded (`G95NC_LOCK_TIMEOUT`, default 9 seconds) and returns a busy error instead of hanging. After a layout or input change the DisplayPort link may drop briefly; a successful write still returns success, with `pending: true` if the panel has not reappeared yet. `getvcp E3` status markers (`0x10xx` in 2-way, `0xC0xx` in 3PBP) are not treated as pane sources; the plugin falls back to the last inputs it wrote.

## CLI

`g95nc-ctl` is `bin/g95nc-ctl` inside the installed plugin folder (`~/.config/omarchy/plugins/laymatt.g95nc/bin/g95nc-ctl`).

```bash
g95nc-ctl detect
g95nc-ctl status --json
g95nc-ctl layout 5050
g95nc-ctl pane-input left dp
g95nc-ctl pane-input right hdmi2
g95nc-ctl input hdmi1
g95nc-ctl audio 0
g95nc-ctl lighting power manual
g95nc-ctl lighting effect Breathing
g95nc-ctl lighting color 24
g95nc-ctl diagnose
```

Bus and binary overrides: `--bus <N>`, `--ddcutil <path>`, `G95NC_BUS`, `G95NC_DDCUTIL`. `--bus` is checked against `ddcutil detect`; if that bus is not a Samsung G95NC the command stops unless you also pass `--force`. Optional config: `~/.config/omarchy/g95nc.json` with `{ "bus": 7 }`. The popover writes the same file when you save a bus override. Lock path defaults to `$XDG_RUNTIME_DIR/g95nc.lock` and can be overridden with `G95NC_LOCK_FILE`. Lock wait defaults to 9 seconds and can be overridden with `G95NC_LOCK_TIMEOUT`.

## Hyprland keybinds

Add to `~/.config/hypr/bindings.lua` (adjust the path if needed):

```lua
local g95 = os.getenv("HOME") .. "/.config/omarchy/plugins/laymatt.g95nc/bin/g95nc-ctl"

o.bind("SUPER + SHIFT + 1", "G95NC single", g95 .. " layout single")
o.bind("SUPER + SHIFT + 2", "G95NC 50/50", g95 .. " layout 5050")
o.bind("SUPER + SHIFT + 3", "G95NC 3PBP", g95 .. " layout 3pbp-255025")
o.bind("SUPER + SHIFT + P", "G95NC PIP", g95 .. " layout pip")
o.bind("SUPER + SHIFT + L", "G95NC lights", g95 .. " lighting power manual")
```

IPC (shell must be running):

```bash
omarchy-shell laymatt.g95nc status
omarchy-shell laymatt.g95nc layout 5050
```

## Troubleshooting

- **Monitor not detected.** Run `ddcutil detect` and look for the Odyssey G95NC. Then `g95nc-ctl --bus <N> detect` or set the widget's I2C bus override. If that bus is a different monitor, pass `--force` only when you are sure it is the G95NC. Product codes also appear as `0x7476` (DP), `0x747A` (PBP), `0x73D0` (HDMI), and `0x73D3` / `SAM73D3`; model-name fallback covers those.
- **Firmware below 1009.2.** `getvcp E2` returns unsupported. Flash `1009.2`. PBP/PIP writes will not work until then.
- **Permission denied on `/dev/i2c-*`.** Load `i2c-dev` and add your user to the `i2c` group.
- **US `0x02` quirk.** Never send `setvcp E2 0x02`. This plugin refuses that value.
- **2-way split ignored from Single, PIP, or 3PBP.** Expected on US firmware; the controller arms with `0x01` first.
- **CoreSync.** Lighting registers are read-only while CoreSync is active (`0xF8 = 0x03`). Turn CoreSync off in the OSD.

## Remove

```bash
omarchy plugin remove laymatt.g95nc
```

## Development

```bash
scripts/check.sh
```

Tests mock `ddcutil`; no monitor is required.

## License

[MIT](LICENSE)
