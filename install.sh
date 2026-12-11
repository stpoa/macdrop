#!/usr/bin/env bash
set -euo pipefail

BIN_DIR="${BIN_DIR:-$HOME/bin}"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: swiftc not found. Install Xcode Command Line Tools with: xcode-select --install" >&2
  exit 1
fi

mkdir -p "$BIN_DIR"

echo "Compiling macdrop-rx..."
swiftc -O macdrop-rx.swift \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info-rx.plist \
  -o "$BIN_DIR/macdrop-rx"
codesign --force --sign - "$BIN_DIR/macdrop-rx"

echo "Compiling macdrop-tx..."
swiftc -O macdrop-tx.swift \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info-tx.plist \
  -o "$BIN_DIR/macdrop-tx"
codesign --force --sign - "$BIN_DIR/macdrop-tx"

chmod 755 "$BIN_DIR/macdrop-rx" "$BIN_DIR/macdrop-tx"

echo
echo "Installed:"
echo "  $BIN_DIR/macdrop-rx"
echo "  $BIN_DIR/macdrop-tx"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *)
    echo
    echo "Note: $BIN_DIR is not in your PATH. Add it to ~/.zshrc:"
    echo "  export PATH=\"$BIN_DIR:\$PATH\""
    ;;
esac

echo
echo "Quick start:"
echo "  Receiver Mac: $BIN_DIR/macdrop-rx"
echo "  Sender Mac:   $BIN_DIR/macdrop-tx       # send clipboard text"
echo "                $BIN_DIR/macdrop-tx -s    # interactive screenshot -> remote clipboard"
