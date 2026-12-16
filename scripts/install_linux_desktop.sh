#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUNDLE_SRC="$ROOT_DIR/app/build/linux/x64/release/bundle"
INSTALL_DIR="$HOME/.local/share/gba-linksync"
BIN_DIR="$HOME/.local/bin"
APPS_DIR="$HOME/.local/share/applications"
ICONS_256_DIR="$HOME/.local/share/icons/hicolor/256x256/apps"
ICONS_512_DIR="$HOME/.local/share/icons/hicolor/512x512/apps"

if [ ! -x "$BUNDLE_SRC/gba_linksync" ]; then
  echo "==> Release bundle not found, building Linux release first..."
  (cd "$ROOT_DIR/app" && flutter build linux --release)
fi

echo "==> Installing GBA LinkSync desktop bundle to $INSTALL_DIR..."
rm -rf "$INSTALL_DIR"
mkdir -p "$INSTALL_DIR" "$BIN_DIR" "$APPS_DIR" "$ICONS_256_DIR" "$ICONS_512_DIR"
cp -a "$BUNDLE_SRC/." "$INSTALL_DIR/"

# Install high-res PNG icons and remove old placeholder SVG if present
rm -f "$HOME/.local/share/icons/hicolor/scalable/apps/gba-linksync.svg"
cp "$ROOT_DIR/scripts/gba-linksync-256.png" "$ICONS_256_DIR/gba-linksync.png"
cp "$ROOT_DIR/scripts/gba-linksync-512.png" "$ICONS_512_DIR/gba-linksync.png"

# Create CLI symlink in ~/.local/bin/gba-linksync
cat > "$BIN_DIR/gba-linksync" <<EOF
#!/usr/bin/env bash
exec "$INSTALL_DIR/gba_linksync" "\$@"
EOF
chmod +x "$BIN_DIR/gba-linksync"

# Register Ubuntu/FreeDesktop .desktop application launcher
DESKTOP_FILE="$APPS_DIR/gba-linksync.desktop"
cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=GBA LinkSync
Comment=Emulatore GBA con Sync Cloud Branching e Joystick Android
Exec=$INSTALL_DIR/gba_linksync
Icon=gba-linksync
Terminal=false
Categories=Game;Emulator;
StartupWMClass=gba_linksync
EOF
chmod +x "$DESKTOP_FILE"

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$APPS_DIR" 2>/dev/null || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -f "$HOME/.local/share/icons/hicolor" 2>/dev/null || true
fi

# Also create a portable distributable tarball in dist/
mkdir -p "$ROOT_DIR/dist"
TARBALL="$ROOT_DIR/dist/GBA-LinkSync-linux-x64.tar.gz"
tar -czf "$TARBALL" -C "$INSTALL_DIR" .

echo ""
echo "✓ Installato nel Menu Applicazioni Ubuntu: $DESKTOP_FILE"
echo "✓ Comando CLI pronto: $BIN_DIR/gba-linksync"
echo "✓ Archivio portabile Linux x64 creato: $TARBALL"
ls -lh "$TARBALL"
