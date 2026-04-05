#!/bin/bash
# (c) Michael-Matta1
# https://github.com/Michael-Matta1/macos-hackintosh-terminals
set -e

echo "========================================="
echo "  wezterm-vm: Software Renderer Build Script"
echo "========================================="
echo ""

# ── 1. Check macOS ────────────────────────────────────────────────────────────
if [[ "$(uname)" != "Darwin" ]]; then
  echo "ERROR: This script is for macOS only."
  exit 1
fi

# ── 2. Check Homebrew ─────────────────────────────────────────────────────────
if ! command -v brew &>/dev/null; then
  echo "Installing Homebrew..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi

# ── 3. Xcode Command Line Tools ───────────────────────────────────────────────
if ! xcode-select -p &>/dev/null; then
  echo "Installing Xcode Command Line Tools..."
  xcode-select --install
  echo "Please complete the Xcode CLT installation and re-run this script."
  exit 1
fi

# ── 4. Install Rust ───────────────────────────────────────────────────────────
# WezTerm is written in Rust — required to build from source
if ! command -v cargo &>/dev/null; then
  echo "[1/6] Installing Rust..."
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
  source "$HOME/.cargo/env"
else
  echo "[1/6] Rust already installed, skipping."
  source "$HOME/.cargo/env"
fi

# ── 5. Clone WezTerm ──────────────────────────────────────────────────────────
echo "[2/6] Cloning WezTerm source..."
if [ -d "wezterm" ]; then
  echo "wezterm directory already exists, pulling latest..."
  cd wezterm && git pull && cd ..
else
  git clone https://github.com/wezterm/wezterm.git
  cd wezterm && git submodule update --init --recursive && cd ..
fi

# ── 6. Apply the software renderer patch ──────────────────────────────────────
# Original: appkit::NSOpenGLPFAAccelerated as u32  → requires hardware GPU
# Patched:  appkit::NSOpenGLPFARendererID as u32 + 0x00020400
#           0x00020400 = kCGLRendererGenericFloatID = Apple's CPU software renderer
# Same concept as the kitty/GLFW patch, just in Rust instead of C
echo "[3/6] Applying software renderer patch..."
PATCH_TARGET="wezterm/window/src/os/macos/window.rs"

if grep -q "NSOpenGLPFAAccelerated" "$PATCH_TARGET"; then
  sed -i '' \
    's/appkit::NSOpenGLPFAAccelerated as u32,/appkit::NSOpenGLPFARendererID as u32,\
                    0x00020400,/' \
    "$PATCH_TARGET"
  echo "✓ Patch applied."
elif grep -q "NSOpenGLPFARendererID" "$PATCH_TARGET"; then
  echo "✓ Patch already applied, skipping."
else
  echo "ERROR: Could not find patch target in $PATCH_TARGET"
  echo "The WezTerm source may have changed. Please open an issue."
  exit 1
fi

# ── 7. Build ──────────────────────────────────────────────────────────────────
# wezterm         → main CLI binary
# wezterm-gui     → the actual GUI window process
# wezterm-mux-server → multiplexer server
echo "[4/6] Building WezTerm (this will take 10-30 minutes)..."
cd wezterm
cargo build --release --bin wezterm --bin wezterm-gui --bin wezterm-mux-server

# ── 8. Package into .app bundle ───────────────────────────────────────────────
echo "[5/6] Packaging into WezTerm-vm.app..."
cp -r assets/macos/WezTerm.app ./WezTerm-vm.app
mkdir -p WezTerm-vm.app/Contents/MacOS
cp target/release/wezterm WezTerm-vm.app/Contents/MacOS/
cp target/release/wezterm-gui WezTerm-vm.app/Contents/MacOS/
cp target/release/wezterm-mux-server WezTerm-vm.app/Contents/MacOS/

# ── 9. Install ────────────────────────────────────────────────────────────────
echo ""
echo "Installing to /Applications/WezTerm-vm.app..."
cp -r WezTerm-vm.app /Applications/WezTerm-vm.app

# ── 10. Self-sign ─────────────────────────────────────────────────────────────
# Without this, macOS blocks launching from Finder/Dock with:
# "The application Dock does not have permission to open (null)."
echo "[6/6] Self-signing the app bundle..."
codesign --force --deep --sign - /Applications/WezTerm-vm.app
xattr -dr com.apple.quarantine /Applications/WezTerm-vm.app

# ── 11. Add to PATH ───────────────────────────────────────────────────────────
echo "Adding WezTerm-vm to PATH..."
WEZTERM_PATH_LINE='export PATH="/Applications/WezTerm-vm.app/Contents/MacOS:$PATH"'

# Create ~/.zshrc if it doesn't exist
touch ~/.zshrc

if ! grep -q "WezTerm-vm.app" ~/.zshrc; then
  echo "$WEZTERM_PATH_LINE" >> ~/.zshrc
  echo "✓ Added to ~/.zshrc"
else
  echo "✓ Already in ~/.zshrc, skipping."
fi

# Also add to ~/.zprofile for login shells (covers all terminal cases on macOS)
touch ~/.zprofile
if ! grep -q "WezTerm-vm.app" ~/.zprofile; then
  echo "$WEZTERM_PATH_LINE" >> ~/.zprofile
  echo "✓ Added to ~/.zprofile"
else
  echo "✓ Already in ~/.zprofile, skipping."
fi

# Apply immediately to the current session so wezterm works right away
export PATH="/Applications/WezTerm-vm.app/Contents/MacOS:$PATH"

echo ""
echo "========================================="
echo "  ✓ Done! WezTerm-vm.app is ready."
echo "========================================="
echo ""

# Verify the install worked
if command -v wezterm &>/dev/null; then
  echo "✓ wezterm is available: $(wezterm --version)"
else
  echo "⚠ wezterm not found in current session."
  echo "  Run: source ~/.zshrc"
fi
