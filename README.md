# macos-hackintosh-terminals

Patch scripts to run GPU-accelerated terminals on macOS without GPU or Metal support. Useful for virtual machines, Hackintosh setups, remote desktops, or any environment where hardware GPU acceleration is unavailable.

Some hypervisors support GPU passthrough, but that requires specific hardware (e.g. AMD GPU), a specific host OS (e.g. Linux), and additional software configuration. This repo bypasses all of those requirements and provides a general solution that works regardless of your setup. The provided scripts automate the process, but may need adapting if the terminals' codebases or dependencies have changed since — the patches and the reasoning behind them are documented here so you can adjust for your specific case.

---

## Table of Contents

- [The Problem](#the-problem)
- [How the Patches Work](#how-the-patches-work)
- [Requirements](#requirements)
- [Usage](#usage)
  - [Alacritty](#alacritty)
  - [kitty](#kitty)
  - [WezTerm](#wezterm)
  - [Ghostty](#ghostty)
- [Configuration](#configuration)
- [Notes](#notes)
- [Troubleshooting](#troubleshooting)

---

## The Problem

GPU-accelerated terminals fail to launch in environments without hardware GPU or Metal support:

```
# kitty
NSOpenGLContext: Failed to find a suitable pixel format
OSError: Failed to create GLFWwindow. kitty requires working OpenGL 3.3 drivers.

# WezTerm
Failed to create window: failed to create NSOpenGLPixelFormat

# Ghostty
error: NoMetalDevice
```

---

## How the Patches Work

### kitty & WezTerm — NSOpenGLPixelFormat patch

Both use Apple's `NSOpenGLPixelFormat` API to request a hardware-accelerated OpenGL context. The fix replaces `NSOpenGLPFAAccelerated` with `NSOpenGLPFARendererID` + `kCGLRendererGenericFloatID` (`0x00020400`), selecting Apple's built-in CPU software renderer — part of macOS itself, no GPU needed.

**kitty** patches `glfw/nsgl_context.m`:
```c
// Before
addAttrib(NSOpenGLPFAAccelerated);
// After
addAttrib(NSOpenGLPFARendererID);
addAttrib(kCGLRendererGenericFloatID);  // 0x00020400
```

**WezTerm** patches `window/src/os/macos/window.rs`:
```rust
// Before
appkit::NSOpenGLPFAAccelerated as u32,
// After
appkit::NSOpenGLPFARendererID as u32,
0x00020400,  // kCGLRendererGenericFloatID
```

### Ghostty — 4 patches required

Ghostty uses Metal on macOS, so a different strategy is needed. The script builds **v1.1.3** — the last release with the GLFW app runtime ([removed in v1.2.0](https://ghostty.org/docs/install/release-notes/1-2-0)). Building with `-Dapp-runtime=glfw` switches from Metal support to OpenGL/GLFW.

**Patch 1** — `glfw/nsgl_context.m`: same NSOpenGL fix as kitty.

**Patch 2a** — `src/build/SharedDeps.zig`: skip Metal shader compilation. Even for GLFW builds, Ghostty's build system invokes `xcrun metal`, which requires full Xcode. Setting `self.metallib = null` skips `MetallibStep`:
```zig
self.metallib = null; // metallib skipped (GLFW/VM build)
```

**Patch 2b** — `src/build/SharedDeps.zig`: guard metallib usage with a null check so the build doesn't crash on the above.

**Patch 3** — `src/renderer/metal/shaders.zig`: Zig compiles all source files regardless of the selected runtime. The Metal renderer embeds the `.metallib` binary at compile time — stub it with an empty byte array:
```zig
&[_]u8{},  // metallib stub for GLFW/VM build
```

**Patch 4** — `src/renderer.zig`: Ghostty hardcodes Metal support as the renderer on Darwin. Comment it out so it falls through to OpenGL:
```zig
// if (target.isDarwin()) return .metal;  // disabled for VM build
```

---

## Requirements

- **macOS Intel x86_64** — tested on Sequoia 15.x as a guest VM (VMware Workstation, Windows host)
- **[Homebrew](https://brew.sh)** — installed automatically if absent
- **Xcode Command Line Tools** — `xcode-select --install` (not full Xcode)
- **Rust** — WezTerm only; installed automatically via `rustup` if absent
- **Zig 0.13.0** — Ghostty only; downloaded locally by the script (Homebrew Zig is too new for Ghostty 1.1.3)

> **Apple Silicon / ARM:** untested. The Ghostty script downloads the x86_64 Zig 0.13.0 tarball; update the download URL in `patch-ghostty.sh` for ARM.

---

## Usage

```bash
git clone https://github.com/Michael-Matta1/macos-hackintosh-terminals.git
cd macos-hackintosh-terminals
```

### Alacritty

Alacritty works out of the box without any source patching — install it via Homebrew, then clear the quarantine flag macOS sets on unsigned downloads:

```bash
brew install --cask alacritty
xattr -dr com.apple.quarantine /Applications/Alacritty.app
```

If macOS still blocks the launch, allow it manually: **System Settings → Privacy & Security → scroll down → Open Anyway** next to Alacritty.

### kitty

Installs as `/Applications/kitty-vm.app` — build time ~5 min.

```bash
chmod +x patch-kitty.sh && ./patch-kitty.sh
source ~/.zshrc
```

Installs brew packages `go python pkg-config xxhash harfbuzz lcms2 simde`, the `font-symbols-only-nerd-font` cask (required by kitty's build system), and Sphinx extensions for man page generation.

### WezTerm

Installs as `/Applications/WezTerm-vm.app` — build time **10–30 min** (~300 Rust crates).

```bash
chmod +x patch-wezterm.sh && ./patch-wezterm.sh
source ~/.zshrc
```

Builds three binaries: `wezterm` (CLI), `wezterm-gui` (GUI process), and `wezterm-mux-server` (multiplexer daemon) — all three are required.

### Ghostty

Builds **v1.1.3** specifically. Installs as `/Applications/ghostty-vm.app` — build time ~10 min.

```bash
chmod +x patch-ghostty.sh && ./patch-ghostty.sh
source ~/.zshrc
```

Downloads the official Ghostty 1.1.3 DMG (~100 MB) to extract `Info.plist` for the app bundle. Saved to `~/Downloads/Ghostty.dmg` — can be deleted after building.

---

## Configuration

The patched builds read from the same config paths as the official releases:

| Terminal | Config path |
|----------|-------------|
| Alacritty | `~/.config/alacritty/alacritty.toml` |
| kitty | `~/.config/kitty/kitty.conf` |
| WezTerm | `~/.config/wezterm/wezterm.lua` |
| Ghostty | `~/Library/Application Support/com.mitchellh.ghostty/config` |

---

## Notes

- Software rendering is slightly slower than GPU-accelerated rendering, but perfectly usable for day-to-day terminal work.
- kitty and WezTerm build from the latest `main` — re-run the script to update; `git pull` is handled automatically.
- Ghostty is pinned to v1.1.3. The GLFW app runtime was permanently removed in v1.2.0 and newer versions cannot be built with this approach.
- Ghostty GLFW mode: native macOS tabs and splits are unavailable. Core terminal functionality works fully.
- The `-vm` bundle names avoid conflicting with any officially installed versions.

---

## Troubleshooting

**"The application Dock does not have permission to open (null)"**  
The scripts self-sign automatically. If it failed or you built manually (replace with the relevant app name):
```bash
codesign --force --deep --sign - /Applications/kitty-vm.app
xattr -dr com.apple.quarantine /Applications/kitty-vm.app
```

**WezTerm: `front_end = "Software"` in config doesn't help**  
WezTerm crashes before reading the config — the patch must be applied at build time.

**Ghostty: `error: NoMetalDevice` after building**  
Patch 4 didn't apply. Verify:
```bash
grep "isDarwin" ghostty/src/renderer.zig
# Expected: // if (target.isDarwin()) return .metal;  // disabled for VM build
```

**Ghostty: "nsgl_context.m not found in Zig cache"**  
The dependency fetch didn't complete. Run manually inside the `ghostty` directory (the build will fail — that's expected, you just need the cache populated):
```bash
./zig-macos-x86_64-0.13.0/zig build -Dapp-runtime=glfw -Dsentry=false
```

**kitty: `sphinx-build: command not found` during `make docs`**  
Export the Homebrew Python path before running `make` manually:
```bash
export PATH="/usr/local/opt/python@3.14/bin:$PATH"
```
