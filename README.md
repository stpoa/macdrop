# MacDrop

2-way clipboard text and image bridge between two Macs over **Bluetooth Low Energy (BLE)** — with zero network interfaces, no iCloud, no Wi-Fi, and no external dependencies.

Run `macdrop` on **both Macs**: each Mac listens for incoming transfers and can send its clipboard back anytime — either by pressing **`Enter`** right in the `macdrop` terminal or via a global **Shortcuts** hotkey (`macdrop send`).

## Why BLE instead of USB-C / Thunderbolt Bridge?

Connecting two Macs with a USB-C / Thunderbolt cable creates a full Ethernet-over-Thunderbolt network interface. In managed corporate environments, plugging in a second host over USB/Thunderbolt or bridging network interfaces often triggers DLP alerts or is blocked by peripheral device policies.

MacDrop communicates strictly at the **BLE GATT application layer** using CoreBluetooth — it never creates a network interface and works even when both machines are on completely separate networks or offline.

---

## Requirements

- Two Macs with Bluetooth enabled
- Swift / Xcode Command Line Tools (`swiftc` is preinstalled with Xcode CLT; install if missing with `xcode-select --install`)
- Bluetooth permission granted to your terminal app (and Shortcuts, if using global hotkeys) in **System Settings → Privacy & Security → Bluetooth**

---

## Installation

Clone the repo on each Mac and run `./install.sh` (compiles a single native `-O` binary `~/bin/macdrop`, plus `macdrop-rx` / `macdrop-tx` symlinks for compatibility):

```bash
git clone https://github.com/stpoa/macdrop.git
cd macdrop
./install.sh
```

Or compile via `make`:

```bash
make install          # installs to ~/bin
make install PREFIX=/usr/local/bin
```

Or run directly without compiling:

```bash
swift macdrop.swift
```

---

## Usage

### 2-Way Mode (Recommended)

Run `macdrop` on **both Macs**:

```bash
~/bin/macdrop
```

Each Mac:
1. Listens on BLE for incoming text (`TXT`) and images (`IMG`), places them directly into the macOS clipboard (`NSPasteboard.general`), saves the latest received image to `/tmp/macdrop_last.jpg`, and plays a system beep (`NSSound.beep()`).
2. Accepts interactive commands right in the same terminal:
   - **`Enter`** — sends your current clipboard (auto-detects text or image, e.g. after `Cmd + Ctrl + Shift + 4`) to the other Mac
   - **`<text>` + `Enter`** — sends the typed text directly
   - **`/s` + `Enter`** — captures an interactive screenshot (`screencapture -i`) and sends it
   - **`/q` + `Enter`** — quits

### One-Shot Send (`macdrop send` / `macdrop-tx`)

You can also trigger a one-shot transfer from another terminal or from macOS **Shortcuts** (works simultaneously while `macdrop` is listening):

```bash
# Auto-detect clipboard content (text OR image, e.g. after Cmd+Ctrl+Shift+4)
~/bin/macdrop send

# Explicitly send an image from the clipboard (compressed to JPEG)
~/bin/macdrop send -i

# Interactive area screenshot (requires Screen Recording permission) -> JPEG -> remote clipboard
~/bin/macdrop send -s

# Send text directly
~/bin/macdrop send -t "hello from work mac"

# Send a file (image or UTF-8 text)
~/bin/macdrop send -f ./diagram.png

# Read from stdin
pbpaste | ~/bin/macdrop send -
```

*(Aliases `~/bin/macdrop-rx` and `~/bin/macdrop-tx` also work as before.)*

> **Corporate Mac tip (no Screen Recording permission needed):** If MDM blocks Screen Recording permission for Terminal/Shortcuts so `-s` cannot run `screencapture`, use macOS's built-in **`Cmd + Ctrl + Shift + 4`** to capture a region to your clipboard, then press **`Enter`** in `macdrop` or trigger **`~/bin/macdrop send`** via Shortcuts.

> **Multiple pairs of Macs nearby:** Give each pair distinct names with `--name` and `--to`, e.g. on Mac A: `macdrop --name WorkMac --to HomeMac`, and on Mac B: `macdrop --name HomeMac --to WorkMac`.

---

## 1-Keystroke Setup with macOS Shortcuts

Set up a global keyboard shortcut on your sending Mac using the built-in **Shortcuts** app:

1. Open **Shortcuts** → create a new shortcut → add **Run Shell Script**.
2. Command:
   ```bash
   ~/bin/macdrop send
   ```
   *(Sends whatever is currently in your clipboard — text or an image captured with `Cmd + Ctrl + Shift + 4`.)*
3. In the shortcut's **Details (i)** panel, enable **Use as Quick Action / Keyboard Shortcut** and assign a hotkey (e.g. `Cmd + Shift + 2`).

---

## CLI Reference

### `macdrop [listen]` (2-way peer)

| Option | Description | Default |
|---|---|---|
| `--name <name>` | BLE advertised name for this Mac | `MacDrop` |
| `--to <name>` | Only send to a peer advertising this BLE name | any `MacDrop` service |
| `--out <path>` | Path where the latest received image is saved | `/tmp/macdrop_last.jpg` |
| `--no-save` | Do not write received images to disk | `false` |
| `--no-beep` | Disable system beep after receiving | `false` |
| `--no-interactive` | Disable interactive terminal commands | `false` |
| `--uuid <uuid>` | Override primary BLE service UUID | `7E570001-0000-1000-8000-00805F9B34FB` |
| `-v, --verbose` | Print diagnostic logs | `false` |
| `-h, --help` | Show help | |

### `macdrop send` (or `macdrop-tx`)

| Option | Description | Default |
|---|---|---|
| `-i, --image` | Force reading an image from the clipboard | auto-detects text or image |
| `-s, --screenshot` | Interactive screenshot (`screencapture -i`) resized & compressed | auto clipboard mode |
| `-t, --text <text>` | Send text passed directly as an argument | |
| `-f, --file <path>` | Send an image or UTF-8 text file | |
| `-, --stdin` | Read payload from stdin | |
| `--to <name>` / `--name <name>` | Connect only to a receiver advertising this BLE name | any `MacDrop` service |
| `--max-width <px>` | Max image dimension in pixels | `2048` |
| `--quality <1-100>` | JPEG quality for images | `90` |
| `--raw` | Send image without resizing or JPEG re-encoding | `false` |
| `--chunk-size <bytes>` | Max BLE chunk size in bytes | `512` |
| `--fast` | Use paced `writeWithoutResponse` instead of acknowledged writes | `false` |
| `--timeout <sec>` | Discovery / inactivity timeout in seconds | `15` |
| `--uuid <uuid>` | Override primary BLE service UUID | `7E570001-0000-1000-8000-00805F9B34FB` |
| `-v, --verbose` | Print diagnostic logs to stderr | `false` |
| `-h, --help` | Show help | |

---

## Troubleshooting

- **Bluetooth permission denied / `state: unknown`:** Open **System Settings → Privacy & Security → Bluetooth** and allow access for Terminal, iTerm2, and/or Shortcuts.
- **`Peer removed pairing information (CBError 14)`:** On **both** Macs, open **System Settings → Bluetooth**. If the other Mac (or `MacDrop`) is listed, click **(i) → Forget This Device**, then toggle Bluetooth off and back on (or run `sudo pkill bluetoothd`).
- **Permission prompt never appears in Shortcuts:** Run `~/bin/macdrop send` once from Terminal first, or trigger the shortcut directly from the Shortcuts app so macOS prompts for Bluetooth permissions.
