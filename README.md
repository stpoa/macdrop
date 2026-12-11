# MacDrop

Send clipboard text and interactive screenshots from one Mac to another over **Bluetooth Low Energy (BLE)** — with zero network interfaces, no iCloud, no Wi-Fi, and no external dependencies.

Built for fast one-shortcut transfers between two Macs (for example, sending a UI screenshot from a work laptop to a personal Mac and pasting it with `Cmd+V`, then sending generated text back).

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

Clone the repo on each Mac and run `./install.sh` (compiles native `-O` binaries into `~/bin` so commands launch in a fraction of a second):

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
swift macdrop-rx.swift
swift macdrop-tx.swift -s
```

---

## Usage

### 1. Start the receiver (`macdrop-rx`)

On the receiving Mac (e.g., your personal Mac):

```bash
~/bin/macdrop-rx
```

When a payload arrives, `macdrop-rx` copies it directly to the macOS clipboard (`NSPasteboard.general`), saves the latest screenshot to `/tmp/macdrop_last.jpg`, and plays a system beep (`NSSound.beep()`) so you know it is ready to paste (`Cmd+V`).

### 2. Send from the other Mac (`macdrop-tx`)

On the sending Mac:

```bash
# Send current clipboard content (auto-detects text OR image, e.g. after Cmd+Ctrl+Shift+4)
~/bin/macdrop-tx

# Explicitly send an image from the clipboard (compressed to JPEG)
~/bin/macdrop-tx -i

# Interactive area screenshot (requires Screen Recording permission) -> JPEG -> remote clipboard
~/bin/macdrop-tx -s

# Send text directly
~/bin/macdrop-tx -t "hello from work mac"

# Send a file (image or UTF-8 text)
~/bin/macdrop-tx -f ./diagram.png

# Read from stdin
pbpaste | ~/bin/macdrop-tx -
```

> **Corporate Mac tip (no Screen Recording permission needed):** If MDM blocks Screen Recording permission for Terminal/Shortcuts so `-s` cannot run `screencapture`, use macOS's built-in **`Cmd + Ctrl + Shift + 4`** to capture a region to your clipboard, then run **`~/bin/macdrop-tx`** (or trigger your shortcut). It automatically compresses the clipboard image to JPEG and sends it over BLE.

> **Tip (two-way transfers):** You can install MacDrop on both Macs and swap roles anytime by running `macdrop-rx` on whichever Mac should receive. If multiple pairs of Macs are in the same room, give each pair a distinct `--name` (e.g., `macdrop-rx --name DeskMac` and `macdrop-tx --name DeskMac`).

---

## 1-Keystroke Setup with macOS Shortcuts

Set up global keyboard shortcuts on your sending Mac using the built-in **Shortcuts** app:

1. Open **Shortcuts** → create a new shortcut → add **Run Shell Script**.
2. **Send clipboard (text or image after `Cmd + Ctrl + Shift + 4`)** (e.g., `Cmd + Shift + 2`):
   ```bash
   ~/bin/macdrop-tx
   ```
3. *(Optional, if Screen Recording is allowed)* **Direct screenshot to remote clipboard** (e.g., `Cmd + Shift + 1`):
   ```bash
   ~/bin/macdrop-tx -s
   ```
4. In each shortcut's **Details (i)** panel, enable **Use as Quick Action / Keyboard Shortcut** and assign your hotkey.

---

## CLI Reference

### `macdrop-rx`

| Option | Description | Default |
|---|---|---|
| `--name <name>` | BLE advertised local name | `MacDrop` |
| `--out <path>` | Path where the latest received image is saved | `/tmp/macdrop_last.jpg` |
| `--no-save` | Do not write received images to disk | `false` |
| `--no-beep` | Disable system beep after receiving | `false` |
| `--uuid <uuid>` | Override primary BLE service UUID | `7E570001-0000-1000-8000-00805F9B34FB` |
| `-v, --verbose` | Print diagnostic logs | `false` |
| `-h, --help` | Show help | |

### `macdrop-tx`

| Option | Description | Default |
|---|---|---|
| `-i, --image` | Force reading an image from the clipboard | auto-detects text or image |
| `-s, --screenshot` | Interactive screenshot (`screencapture -i`) resized & compressed | auto clipboard mode |
| `-t, --text <text>` | Send text passed directly as an argument | |
| `-f, --file <path>` | Send an image or UTF-8 text file | |
| `-, --stdin` | Read payload from stdin | |
| `--name <name>` | Connect only to a receiver advertising this BLE name | any `MacDrop` service |
| `--max-width <px>` | Max image dimension in pixels | `1280` |
| `--quality <1-100>` | JPEG quality for images | `70` |
| `--raw` | Send image without resizing or JPEG re-encoding | `false` |
| `--chunk-size <bytes>` | Max BLE chunk size in bytes | `512` |
| `--fast` | Use paced `writeWithoutResponse` instead of acknowledged writes | `false` |
| `--timeout <sec>` | Discovery / inactivity timeout in seconds | `15` |
| `--uuid <uuid>` | Override primary BLE service UUID | `7E570001-0000-1000-8000-00805F9B34FB` |
| `-v, --verbose` | Print diagnostic logs to stderr | `false` |
| `-h, --help` | Show help | |

---

## How It Works

`macdrop-rx` advertises a custom BLE GATT service (`7E570001-0000-1000-8000-00805F9B34FB`) with two characteristics:

- `7E570003-...` (**Control**, Write with Response): receives `"TXT"` or `"IMG"` to start a transfer, and `"EOF"` when all bytes have been sent.
- `7E570002-...` (**Data**, Write without Response): streams payload chunks sized to the negotiated BLE ATT MTU (`maximumWriteValueLength(for: .withoutResponse)`).

On `"EOF"`, `macdrop-rx` decodes the buffered bytes as UTF-8 text or `NSImage` and places the result onto `NSPasteboard.general`.

---

## Troubleshooting

- **Bluetooth permission denied / `Timeout while waiting for Bluetooth`:** Open **System Settings → Privacy & Security → Bluetooth** and allow access for Terminal, iTerm2, and/or Shortcuts.
- **Timeout or Bluetooth disconnecting during transfer:** Run `~/bin/macdrop-tx -v` and `~/bin/macdrop-rx -v` to see the exact step where it stalls. By default MacDrop uses acknowledged writes (`.withResponse`) so it will not flood `bluetoothd` or drop other Bluetooth peripherals; if your two Macs were previously paired in **System Settings → Bluetooth**, click **Forget This Device** on both Macs (raw CoreBluetooth links do not use system-level pairing and stale keys can cause drops). If `bluetoothd` is stuck, restart it on either Mac with `sudo pkill bluetoothd`.
- **`Timeout while scanning for receiver`:** Make sure `macdrop-rx` is running and printed `Listening on BLE as "MacDrop"` on the receiving Mac.
- **Permission prompt never appears in Shortcuts:** Run `~/bin/macdrop-tx` once from Terminal first, or trigger the shortcut directly from the Shortcuts app so macOS prompts for Bluetooth and Screen Recording permissions.
