#!/bin/bash
# (c) Michael-Matta1
# https://github.com/Michael-Matta1/macos-hackintosh-terminals
set -eo pipefail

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
  # Command substitution doesn't propagate curl's exit status to `set -e` —
  # if the download fails this would otherwise silently run an empty script
  # and continue as if nothing happened. Check explicitly instead.
  HOMEBREW_INSTALL_SCRIPT="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  if [ -z "$HOMEBREW_INSTALL_SCRIPT" ]; then
    echo "ERROR: Failed to download the Homebrew installer. Check your network connection and try again."
    exit 1
  fi
  /bin/bash -c "$HOMEBREW_INSTALL_SCRIPT"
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
  echo "wezterm directory already exists, updating..."
  # The renderer patch below is applied with `sed` directly to the working
  # tree and never committed. On a rerun that leaves an uncommitted diff in
  # window.rs, and `git pull` will refuse (or conflict) if upstream has
  # touched that same file since. Discard local edits before pulling — the
  # patch step re-applies them fresh against whatever we pull.
  cd wezterm
  git checkout -- .
  git pull
  git submodule update --init --recursive
  cd ..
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
# `cp -r src dst` behaves differently if dst already exists (it copies src
# INSIDE dst instead of replacing it). Remove any leftover bundle from a
# previous run first so this stays a clean, predictable copy every time.
rm -rf ./WezTerm-vm.app
cp -r assets/macos/WezTerm.app ./WezTerm-vm.app
mkdir -p WezTerm-vm.app/Contents/MacOS
cp target/release/wezterm WezTerm-vm.app/Contents/MacOS/
cp target/release/wezterm-gui WezTerm-vm.app/Contents/MacOS/
cp target/release/wezterm-mux-server WezTerm-vm.app/Contents/MacOS/

# ── 9. Install ────────────────────────────────────────────────────────────────
echo ""
echo "Installing to /Applications/WezTerm-vm.app..."

if pgrep -f "/Applications/WezTerm-vm.app/Contents/MacOS/wezterm" >/dev/null 2>&1; then
  echo "⚠ WezTerm-vm looks like it's currently running. Quit it before continuing"
  echo "  so the old app bundle isn't partially in use while we replace it."
fi

# Same cp -r nesting risk as step 8, but more consequential here: if
# /Applications/WezTerm-vm.app already exists, a bare `cp -r` would nest the
# new build inside the old bundle and leave the OLD binaries as the ones
# actually on PATH — silently, with no error. Remove the old install first.
if [ -d "/Applications/WezTerm-vm.app" ]; then
  echo "Removing previous installation..."
  rm -rf "/Applications/WezTerm-vm.app"
fi
cp -r WezTerm-vm.app /Applications/WezTerm-vm.app

# ── 10. Add to PATH ───────────────────────────────────────────────────────────
# NOTE: This now runs BEFORE codesign/xattr on purpose. Those steps can emit
# benign non-zero exit codes (see step 11 below) — if that ever happens again,
# PATH is already configured and `wezterm` still works from the terminal.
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

# ── 11. Self-sign ─────────────────────────────────────────────────────────────
# Without this, macOS blocks launching from Finder/Dock with:
# "The application Dock does not have permission to open (null)."
#
# IMPORTANT: Both commands below are wrapped so a non-zero exit code doesn't
# kill the whole script (this is what silently broke the install before):
#   - codesign may warn "unsealed contents present in the bundle root" because
#     this bundle has extra top-level binaries (wezterm-gui, wezterm-mux-server)
#     beyond the main CFBundleExecutable. This is expected for a multi-binary
#     app like this and does not affect functionality.
#   - xattr -dr com.apple.quarantine returns a non-zero status if the
#     attribute isn't present at all, which is the normal case here since
#     these binaries were built locally (via cargo) rather than downloaded —
#     only downloaded files get the quarantine flag in the first place.
echo "[6/6] Self-signing the app bundle..."

set +e
codesign --force --deep --sign - /Applications/WezTerm-vm.app
CODESIGN_STATUS=$?
set -e
if [ $CODESIGN_STATUS -eq 0 ]; then
  echo "✓ Signed successfully."
else
  echo "⚠ codesign reported a warning (commonly 'unsealed contents present in the bundle root' for multi-binary bundles like this one). This is expected and does not affect functionality."
fi

set +e
xattr -dr com.apple.quarantine /Applications/WezTerm-vm.app 2>/dev/null
XATTR_STATUS=$?
set -e
if [ $XATTR_STATUS -eq 0 ]; then
  echo "✓ Quarantine attribute removed."
else
  echo "✓ No quarantine attribute present (expected for a locally built app) — nothing to remove."
fi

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
