# DisplayBar Status Bar App

This directory contains the menu bar app and helper binaries used by DisplayBar.

## Build

```zsh
./statusbar-tool/build.sh
```

The build script compiles:

- `Sources/DisplayBar/main.swift`, `DisplaySupport.swift`, and `DisplayPreset.swift` into `build/DisplayBar.app`
- `hdrctl.c` into `build/hdrctl`
- `profilectl.c` into `build/profilectl`
- helper copies into `build/DisplayBar.app/Contents/Resources`

Building requires the original Homebrew `displayplacer` (or an existing bundled
original). The patched rescue binary is never substituted for mode changes.

## Regression Checks

```zsh
./statusbar-tool/test.sh
DISPLAYBAR_TEST_DISPLAYPLACER=/opt/homebrew/bin/displayplacer ./statusbar-tool/test.sh
```

Checks cover mode parsing/selection/read-back, backup exclusion, mode-specific
bit-depth writes, HDR state agreement, same-name ICC choices, default snapshot
persistence/restoration (including missing screens, changed mode IDs, embedded ICC
profiles and partial failures), and both C helpers.
The optional live check reads display modes and validates a current-hardware
snapshot in a temporary directory. Tests use temporary fixtures and
mock HDR/ColorSync setters; they do not change display settings.

## Package

From the repository root:

```zsh
./scripts/package-dmg.sh
```

This creates:

```text
dist/DisplayBar-0.1.0.dmg
```

The DMG contains `DisplayBar.app` and an `Applications` shortcut for drag-and-drop
installation.

## Run

```zsh
./statusbar-tool/run.sh
```

Or:

```zsh
open ./statusbar-tool/build/DisplayBar.app
```

## Runtime Dependencies

- Bundled `DisplayBar.app/Contents/Resources/displayplacer`
- Bundled `DisplayBar.app/Contents/Resources/displayplacer-patched` for rescue wakeups
- Homebrew `displayplacer` fallback at `/opt/homebrew/bin/displayplacer` or `/usr/local/bin/displayplacer`
- macOS AppKit, CoreGraphics, CoreDisplay/SkyLight private symbols, and ColorSync

Set a custom `displayplacer` path:

```zsh
DISPLAYPLACER=/path/to/displayplacer ./statusbar-tool/run.sh
```

Set a custom project root:

```zsh
DISPLAY_CONTROL_TOOL_HOME=/path/to/display-control-tool ./statusbar-tool/run.sh
```

## UI Behavior

The app uses an `NSPopover` instead of an `NSMenu` so controls can be clicked
without closing the panel. Display-changing actions refresh the display list and
rebuild the popover while preserving scroll position. Color profile changes do
not rebuild the whole popover on success: they read back the profile and update
the color controls locally, which avoids unnecessary UI jumping. Screen disabling
and main-only/secondary-only projection execute without confirmation.

The main display list shows only currently active displays. Previously seen
disabled/offline displays appear in a separate recovery section.

The global controls can save the current configuration as the default snapshot or
restore it. The independent JSON snapshot survives restarts, records every online
or remembered display, and embeds readable ICC profile bytes. Restore resolves
stable identities and fresh mode IDs, enables required screens first, restores mode,
HDR, link requests, colors and brightness, then disables saved-off screens and applies
layout/mirroring. It verifies the result and reports partial failures. It preserves
the last usable display when the desired screen is unavailable. New unmatched screens
are left unchanged. Saving again replaces the previous default; neither action runs
automatically on launch.

## Direct Helper Usage

HDR:

```zsh
./statusbar-tool/build/hdrctl status 1 3
./statusbar-tool/build/hdrctl on 1
./statusbar-tool/build/hdrctl off 1
```

ColorSync profiles:

```zsh
./statusbar-tool/build/profilectl list 1 3
./statusbar-tool/build/profilectl set 1 1 /Library/ColorSync/Profiles/Displays/example.icc
./statusbar-tool/build/profilectl reset 1 1
```

## Implementation Notes

- Layout and enable/disable actions use `displayplacer`. Resolution, refresh rate
  and HiDPI use its exact listed mode; CoreGraphics is an independent fallback
  when no displayplacer modes can be read.
- Color depth changes only `BitDepth` in an existing WindowServer record matching
  the current mode/HDR state. Saved configuration is not a physical-link measurement.
- Launch at login is implemented with a per-user `LaunchAgent`.
- HDR uses private macOS APIs and verifies the state after toggling.
- Color profiles use ColorSync device APIs via `profilectl`.

## Warnings

Building currently emits three non-fatal warnings:

- `NSBox.borderType` is deprecated.
- `CGDisplayMode.pixelEncoding` is deprecated.
- Legacy `NSMenu` code remains after an early `return` in `rebuildMenu()`.

These are cleanup items; they do not prevent the current popover app from running.
