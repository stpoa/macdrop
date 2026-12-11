#!/usr/bin/env bash
set -euo pipefail

BIN_DIR="${BIN_DIR:-$HOME/bin}"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: swiftc not found. Install Xcode Command Line Tools with: xcode-select --install" >&2
  exit 1
fi

mkdir -p "$BIN_DIR"

echo "Compiling macdrop..."
swiftc -O macdrop.swift \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist \
  -o "$BIN_DIR/macdrop"
codesign --force --sign - "$BIN_DIR/macdrop"
chmod 755 "$BIN_DIR/macdrop"

ln -sf macdrop "$BIN_DIR/macdrop-rx"
ln -sf macdrop "$BIN_DIR/macdrop-tx"

echo
echo "Installed:"
echo "  $BIN_DIR/macdrop"
echo "  $BIN_DIR/macdrop-rx -> macdrop"
echo "  $BIN_DIR/macdrop-tx -> macdrop"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *)
    echo
    echo "Note: $BIN_DIR is not in your PATH. Add it to ~/.zshrc:"
    echo "  export PATH=\"$BIN_DIR:\$PATH\""
    ;;
esac

echo
echo "Quick start (2-way mode):"
echo "  Run on BOTH Macs: $BIN_DIR/macdrop"
echo "    - Automatically receives text/images from the other Mac"
echo "    - Press [Enter] in the terminal to send your clipboard back"
echo
echo "One-shot send (for Shortcuts):"
echo "  $BIN_DIR/macdrop send       # send clipboard text or image"
echo "  $BIN_DIR/macdrop send -s    # interactive screenshot -> remote clipboard"
