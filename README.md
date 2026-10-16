# Lowlight

Dim your MacBook keyboard backlight below the lowest setting macOS allows.

A native menu bar slider with Off, 20 discrete steps below the macOS minimum, and System (Apple) mode. Automatically adapts to the host macOS system appearance (including macOS 26 Tahoe styling when built with the macOS 26 SDK).

Also includes a Night Shift-style schedule (Off, Custom, or Sunset to Sunrise) to automatically dim the keyboard backlight. Sunset to Sunrise calculates solar times locally and requires Location Services permission to determine your approximate location.

Automatic keyboard brightness keeps working when in System mode. Lowlight steps aside when you return to System, turn the backlight off, or quit.

## Requirements

- Apple Silicon MacBook
- macOS 15 (Sequoia) or later
- Location Services enabled (for Sunset to Sunrise schedule)

## Install

```sh
brew install --cask isaac-harper/tap/lowlight
```

Or download the latest release (v2.0.0) from Releases, unzip it, and move `Lowlight.app` to Applications.

Because builds are ad-hoc signed (not notarized), right-click > Open the first time, or run `xattr -cr /Applications/Lowlight.app`.

## Compatibility

Tested on Apple Silicon MacBooks.

## Build

```sh
./build.sh
open Lowlight.app
```

## How it works

macOS clamps any nonzero keyboard brightness to a PWM floor, but fades interpolate the raw duty cycle all the way to 0. Lowlight fades down, reads the live duty from the IORegistry, and holds it at the chosen step with slow fades.

Uses private CoreBrightness APIs, so a macOS update may break it.

## License

MIT
