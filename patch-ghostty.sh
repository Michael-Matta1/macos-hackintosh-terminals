#!/bin/bash
# (c) Michael-Matta1
# https://github.com/Michael-Matta1/macos-hackintosh-terminals
set -e

echo "========================================="
echo "  ghostty-vm: Software Renderer Build Script"
echo "  Builds Ghostty 1.1.3 with OpenGL/GLFW"
echo "  for macOS VMware guests (no Metal/GPU)"
echo "========================================="
echo ""

# ── 1. Check macOS ────────────────────────────────────────────────────────────
if [[ "$(uname)" != "Darwin" ]]; then
  echo "ERROR: This script is for macOS only."
  exit 1
fi

# ── 2. Check architecture ─────────────────────────────────────────────────────
ARCH=$(uname -m)
if [[ "$ARCH" != "x86_64" ]]; then
  echo "WARNING: This script was tested on Intel x86_64. You are on $ARCH."
  echo "Proceeding anyway — adjust ZIG_URL below if needed."
fi

# ── 3. Check Homebrew ─────────────────────────────────────────────────────────
if ! command -v brew &>/dev/null; then
  echo "Installing Homebrew..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi

# ── 4. Xcode Command Line Tools ───────────────────────────────────────────────
if ! xcode-select -p &>/dev/null; then
  echo "Installing Xcode Command Line Tools..."
  xcode-select --install
  echo "Please complete the Xcode CLT installation and re-run this script."
  exit 1
fi

# ── 5. Download Zig 0.13.0 ────────────────────────────────────────────────────
# Ghostty 1.1.3 requires Zig 0.13.0 specifically.
# The system zig (0.15.x from brew) is too new and incompatible.
# We download 0.13.0 locally and use it only for this build.
echo "[1/7] Setting up Zig 0.13.0..."
SCRIPT_DIR="$PWD"
ZIG_DIR="$SCRIPT_DIR/zig-macos-x86_64-0.13.0"
ZIG013="$ZIG_DIR/zig"

if [ ! -f "$ZIG013" ]; then
  echo "Downloading Zig 0.13.0..."
  curl -L https://ziglang.org/download/0.13.0/zig-macos-x86_64-0.13.0.tar.xz -o zig-0.13.0.tar.xz
  tar -xf zig-0.13.0.tar.xz
  rm zig-0.13.0.tar.xz
  echo "✓ Zig 0.13.0 ready at $ZIG013"
else
  echo "✓ Zig 0.13.0 already present, skipping download."
fi

# ── 6. Clone Ghostty v1.1.3 ───────────────────────────────────────────────────
# v1.1.3 is the last version with the GLFW apprt before it was removed in 1.2.0.
# The GLFW apprt uses OpenGL instead of Metal, which works in VMware.
echo "[2/7] Cloning Ghostty v1.1.3..."
if [ -d "ghostty" ]; then
  echo "ghostty directory already exists, skipping clone."
  cd ghostty
else
  git clone https://github.com/ghostty-org/ghostty.git ghostty
  cd ghostty
fi
git checkout v1.1.3

# ── 7. Trigger dependency fetch to populate Zig cache ─────────────────────────
# This fetches mach-glfw (and other deps) into ~/.cache/zig/p/
# The build will fail (breakpad/sentry errors) but that's fine —
# we just need the GLFW source to be downloaded so we can patch it.
# We retry up to 5 times because the fetch can fail with transient network errors
# (e.g. "invalid HTTP response: EndOfStream").
echo "[3/7] Fetching dependencies (build will fail — that's expected)..."
MAX_RETRIES=5
RETRY=0
NSGL_FILE=""
while [ $RETRY -lt $MAX_RETRIES ]; do
  $ZIG013 build -Dapp-runtime=glfw -Dsentry=false 2>&1 | head -5 || true
  NSGL_FILE=$(find ~/.cache/zig -name "nsgl_context.m" 2>/dev/null | head -1)
  if [ -n "$NSGL_FILE" ]; then
    echo "✓ Dependencies fetched (attempt $((RETRY + 1)))."
    break
  fi
  RETRY=$((RETRY + 1))
  echo "  nsgl_context.m not found yet, retrying ($RETRY/$MAX_RETRIES)..."
  sleep 2
done

# ── 8. Patch 1: GLFW nsgl_context.m ──────────────────────────────────────────
# mach-glfw is downloaded into ~/.cache/zig/p/ with a hash-based path.
# We find nsgl_context.m dynamically (don't hardcode the hash).
# Original: ADD_ATTRIB(NSOpenGLPFAAccelerated) → requires hardware GPU
# Patched:  ADD_ATTRIB(NSOpenGLPFARendererID) + ADD_ATTRIB(kCGLRendererGenericFloatID)
#           → forces Apple's CPU software renderer
# Source: https://github.com/glfw/glfw/issues/2080
echo "[4/7] Patching GLFW software renderer..."

if [ -z "$NSGL_FILE" ]; then
  echo "ERROR: nsgl_context.m not found in Zig cache after $MAX_RETRIES attempts."
  echo "Please check your internet connection and re-run the script."
  exit 1
fi

echo "Found: $NSGL_FILE"

if grep -q "NSOpenGLPFAAccelerated" "$NSGL_FILE"; then
  sed -i '' \
    's/ADD_ATTRIB(NSOpenGLPFAAccelerated);/ADD_ATTRIB(NSOpenGLPFARendererID);ADD_ATTRIB(kCGLRendererGenericFloatID);/' \
    "$NSGL_FILE"
  echo "✓ GLFW patch applied."
elif grep -q "kCGLRendererGenericFloatID" "$NSGL_FILE"; then
  echo "✓ GLFW patch already applied, skipping."
else
  echo "ERROR: Could not find NSOpenGLPFAAccelerated in $NSGL_FILE"
  echo "The source may have changed. Please open an issue."
  exit 1
fi

# ── 9. Patch 2: Skip metallib compilation in SharedDeps.zig ──────────────────
# Ghostty's build system compiles Metal shaders even for GLFW builds.
# Metal compiler (xcrun metal) requires full Xcode which we can't install in a VM.
# We skip metallib creation by setting self.metallib = null.
echo "[5/7] Patching build system to skip Metal shader compilation..."

# Patch 2a: Skip MetallibStep creation
python3 -c "
content = open('src/build/SharedDeps.zig').read()
old = '''    self.metallib = MetallibStep.create(b, .{
        .name = \"Ghostty\",
        .target = target,
        .sources = &.{b.path(\"src/renderer/shaders/cell.metal\")},
    });'''
new = '    self.metallib = null; // metallib skipped (GLFW/VM build)'
if old in content:
    open('src/build/SharedDeps.zig', 'w').write(content.replace(old, new))
    print('✓ Patch 2a applied: MetallibStep skipped.')
elif 'metallib skipped' in content:
    print('✓ Patch 2a already applied, skipping.')
else:
    print('ERROR: Could not find MetallibStep.create in SharedDeps.zig')
    exit(1)
"

# Patch 2b: Guard metallib usage with null check
python3 -c "
content = open('src/build/SharedDeps.zig').read()
old = '''        if (self.metallib != null) {
            const metallib = self.metallib.?;
            metallib.output.addStepDependencies(&step.step);
            step.root_module.addAnonymousImport(\"ghostty_metallib\", .{
                .root_source_file = metallib.output,
            });
        }
    } // end isDarwin'''
if old in content:
    print('✓ Patch 2b already applied, skipping.')
    exit(0)

# Apply the full transformation
old2 = '''        const metallib = self.metallib.?;
        metallib.output.addStepDependencies(&step.step);
        step.root_module.addAnonymousImport(\"ghostty_metallib\", .{
            .root_source_file = metallib.output,
        });
    }

    // Other dependencies, mostly pure Zig'''
new2 = '''        if (self.metallib != null) {
            const metallib = self.metallib.?;
            metallib.output.addStepDependencies(&step.step);
            step.root_module.addAnonymousImport(\"ghostty_metallib\", .{
                .root_source_file = metallib.output,
            });
        }
    } // end isDarwin

    // Other dependencies, mostly pure Zig'''
if old2 in content:
    open('src/build/SharedDeps.zig', 'w').write(content.replace(old2, new2))
    print('✓ Patch 2b applied: metallib null guard added.')
else:
    print('ERROR: Could not find metallib usage block in SharedDeps.zig')
    exit(1)
"

# ── 10. Patch 3: Stub out @embedFile in metal/shaders.zig ─────────────────────
# The Metal renderer source tries to embed the metallib binary at compile time.
# Even though GLFW mode never uses the Metal renderer at runtime, Zig still
# compiles all source files. We stub it with an empty byte array.
python3 -c "
content = open('src/renderer/metal/shaders.zig').read()
old = '        @embedFile(\"ghostty_metallib\"),'
new = '        &[_]u8{}, // metallib stub for GLFW/VM build'
if old in content:
    open('src/renderer/metal/shaders.zig', 'w').write(content.replace(old, new))
    print('✓ Patch 3 applied: metallib embedFile stubbed.')
elif 'metallib stub' in content:
    print('✓ Patch 3 already applied, skipping.')
else:
    print('ERROR: Could not find embedFile ghostty_metallib in shaders.zig')
    exit(1)
"

# ── 11. Patch 4: Force OpenGL renderer on macOS ───────────────────────────────
# Ghostty hardcodes Metal as the renderer on macOS (isDarwin).
# VMware macOS guests have no Metal device, causing: error: NoMetalDevice
# We comment out the Metal override so it falls through to OpenGL.
python3 -c "
content = open('src/renderer.zig').read()
old = 'if (target.isDarwin()) return .metal;'
new = '// if (target.isDarwin()) return .metal; // disabled for VM build'
if old in content:
    open('src/renderer.zig', 'w').write(content.replace(old, new))
    print('✓ Patch 4 applied: OpenGL forced on macOS.')
elif 'disabled for VM build' in content:
    print('✓ Patch 4 already applied, skipping.')
else:
    print('ERROR: Could not find isDarwin Metal check in renderer.zig')
    exit(1)
"

# ── 12. Build ──────────────────────────────────────────────────────────────────
# -Dapp-runtime=glfw  → use GLFW instead of AppKit/Metal window management
# -Doptimize=ReleaseFast → optimized build
# -Dsentry=false      → skip breakpad/sentry crash reporter (incompatible with Sequoia SDK)
echo "[6/7] Building Ghostty (this will take a few minutes)..."
$ZIG013 build -Dapp-runtime=glfw -Doptimize=ReleaseFast -Dsentry=false

# ── 13. Package into .app bundle ──────────────────────────────────────────────
echo "[7/7] Packaging and installing..."

# Download official DMG to get Info.plist (needed for macOS app bundle format)
if [ ! -f ~/Downloads/Ghostty.dmg ]; then
  echo "Downloading official Ghostty DMG for Info.plist..."
  curl -L https://release.files.ghostty.org/1.1.3/Ghostty.dmg -o ~/Downloads/Ghostty.dmg
fi

# Mount DMG and extract Info.plist
hdiutil attach ~/Downloads/Ghostty.dmg -quiet || true
sleep 1

# Build the app bundle
mkdir -p ghostty-vm.app/Contents/MacOS
cp zig-out/bin/ghostty ghostty-vm.app/Contents/MacOS/
cp -r zig-out/share ghostty-vm.app/Contents/

# Copy Info.plist from official app
if [ -f "/Volumes/Ghostty/Ghostty.app/Contents/Info.plist" ]; then
  cp /Volumes/Ghostty/Ghostty.app/Contents/Info.plist ghostty-vm.app/Contents/
  echo "✓ Info.plist copied from official DMG."
  hdiutil detach /Volumes/Ghostty -quiet || true
else
  echo "WARNING: Could not find Info.plist from DMG, creating minimal one..."
  cat > ghostty-vm.app/Contents/Info.plist << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>ghostty</string>
  <key>CFBundleIdentifier</key>
  <string>com.mitchellh.ghostty-vm</string>
  <key>CFBundleName</key>
  <string>Ghostty VM</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleVersion</key>
  <string>1.1.3</string>
</dict>
</plist>
PLIST
fi

# Install to /Applications
rm -rf /Applications/ghostty-vm.app
cp -r ghostty-vm.app /Applications/ghostty-vm.app

# ── 14. Self-sign ─────────────────────────────────────────────────────────────
# Without this, macOS blocks launching from Finder/Dock
echo "Self-signing the app bundle..."
codesign --force --deep --sign - /Applications/ghostty-vm.app
xattr -dr com.apple.quarantine /Applications/ghostty-vm.app

# ── 15. Add to PATH ───────────────────────────────────────────────────────────
echo "Adding ghostty-vm to PATH..."
GHOSTTY_PATH_LINE='export PATH="/Applications/ghostty-vm.app/Contents/MacOS:$PATH"'

# Create ~/.zshrc if it doesn't exist
touch ~/.zshrc

if ! grep -q "ghostty-vm.app" ~/.zshrc; then
  echo "$GHOSTTY_PATH_LINE" >> ~/.zshrc
  echo "✓ Added to ~/.zshrc"
else
  echo "✓ Already in ~/.zshrc, skipping."
fi

# Also add to ~/.zprofile for login shells (covers all terminal cases on macOS)
touch ~/.zprofile
if ! grep -q "ghostty-vm.app" ~/.zprofile; then
  echo "$GHOSTTY_PATH_LINE" >> ~/.zprofile
  echo "✓ Added to ~/.zprofile"
else
  echo "✓ Already in ~/.zprofile, skipping."
fi

# Apply immediately to the current session so ghostty works right away
export PATH="/Applications/ghostty-vm.app/Contents/MacOS:$PATH"

echo ""
echo "========================================="
echo "  ✓ Done! ghostty-vm.app is ready."
echo "========================================="
echo ""

# Verify the install worked
if command -v ghostty &>/dev/null; then
  echo "✓ ghostty is available: $(ghostty --version)"
else
  echo "⚠ ghostty not found in current session."
  echo "  Run: source ~/.zshrc"
fi

echo ""
echo "NOTE: GLFW mode has some limitations vs native Ghostty:"
echo "  - No native macOS tabs or splits"
echo "  - Some keyboard shortcuts unimplemented"
echo "  - Core terminal functionality works fully"
