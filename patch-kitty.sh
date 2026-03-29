#!/bin/bash
# (c) Michael-Matta1
# https://github.com/Michael-Matta1/macos-hackintosh-terminals
set -e

echo "========================================="
echo "  kitty-vm: Software Renderer Build Script"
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

# ── 4. Brew dependencies ──────────────────────────────────────────────────────
# go, python        → kitty build system
# pkg-config        → dependency discovery
# xxhash            → required C lib
# harfbuzz          → font shaping
# lcms2             → color management
# simde             → SIMD portability (simd-string build)
echo "[1/6] Installing brew dependencies..."
brew install go python pkg-config xxhash harfbuzz lcms2 simde

# ── 5. Nerd Font ──────────────────────────────────────────────────────────────
# kitty's build system checks for this font and exits if missing
echo "[2/6] Installing Symbols Nerd Font..."
brew install --cask font-symbols-only-nerd-font

# ── 6. Add python to PATH so sphinx-build is found by make ───────────────────
# Without this, make docs fails with "sphinx-build: command not found"
export PATH="/usr/local/opt/python@3.14/bin:$PATH"

# ── 7. Sphinx + extensions ────────────────────────────────────────────────────
# sphinxext-opengraph  → missing module error #1
# sphinx-copybutton    → missing module error #2
# sphinx-inline-tabs   → missing module error #3
# furo                 → missing module error #4
# (furo also pulls in sphinx itself as a dependency)
echo "[3/6] Installing Sphinx and extensions..."
pip3 install \
  sphinxext-opengraph \
  sphinx-copybutton \
  sphinx-inline-tabs \
  furo \
  --break-system-packages

# ── 8. Clone kitty ────────────────────────────────────────────────────────────
echo "[4/6] Cloning kitty source..."
if [ -d "kitty" ]; then
  echo "kitty directory already exists, pulling latest..."
  cd kitty && git pull && cd ..
else
  git clone https://github.com/kovidgoyal/kitty.git
fi

# ── 9. Apply the software renderer patch ──────────────────────────────────────
# Original: addAttrib(NSOpenGLPFAAccelerated)  → requires hardware GPU
# Patched:  addAttrib(NSOpenGLPFARendererID) + addAttrib(kCGLRendererGenericFloatID)
#           → forces Apple's CPU software renderer, works without GPU
# Source: https://github.com/glfw/glfw/issues/2080
echo "[5/6] Applying software renderer patch to GLFW..."
PATCH_TARGET="kitty/glfw/nsgl_context.m"

if grep -q "NSOpenGLPFAAccelerated" "$PATCH_TARGET"; then
  sed -i '' \
    's/addAttrib(NSOpenGLPFAAccelerated);/addAttrib(NSOpenGLPFARendererID);addAttrib(kCGLRendererGenericFloatID);/' \
    "$PATCH_TARGET"
  echo "✓ Patch applied."
elif grep -q "kCGLRendererGenericFloatID" "$PATCH_TARGET"; then
  echo "✓ Patch already applied, skipping."
else
  echo "ERROR: Could not find patch target in $PATCH_TARGET"
  echo "The kitty source may have changed. Please open an issue."
  exit 1
fi

# ── 10. Build ─────────────────────────────────────────────────────────────────
# make           → compiles the binary
# make docs      → generates man pages (required before make app)
# make app       → produces kitty.app bundle
echo "[6/6] Building kitty (this will take a few minutes)..."
cd kitty
make && make docs && make app

# ── 11. Install ───────────────────────────────────────────────────────────────
echo ""
echo "Installing to /Applications/kitty-vm.app..."
cp -r kitty.app /Applications/kitty-vm.app

# ── 12. Self-sign ─────────────────────────────────────────────────────────────
# Without this, macOS blocks launching from Finder/Dock with:
# "The application Dock does not have permission to open (null)."
# Terminal launches work without signing, but GUI launches require it.
echo "Self-signing the app bundle..."
codesign --force --deep --sign - /Applications/kitty-vm.app
xattr -dr com.apple.quarantine /Applications/kitty-vm.app

# ── 13. Add to PATH ───────────────────────────────────────────────────────────
# So that running 'kitty' in terminal uses the patched version
echo "Adding kitty-vm to PATH in ~/.zshrc..."
KITTY_PATH_LINE='export PATH="/Applications/kitty-vm.app/Contents/MacOS:$PATH"'
if ! grep -q "kitty-vm.app" ~/.zshrc; then
  echo "$KITTY_PATH_LINE" >> ~/.zshrc
  echo "✓ Added to ~/.zshrc"
else
  echo "✓ Already in ~/.zshrc, skipping."
fi

echo ""
echo "========================================="
echo "  ✓ Done! kitty-vm.app is ready."
echo "========================================="
echo ""
echo "Run this to apply PATH changes, then verify:"
echo "  source ~/.zshrc"
echo "  which kitty"
echo "  kitty --version"
