# Display Refresh Switch

Display Refresh Switch is a small native macOS menu-bar utility for switching
the active display between its available refresh rates. It is intended for
displays and macOS versions where the refresh-rate control exposed here is
useful.

The application uses AppKit, CoreGraphics, CoreVideo, and Darwin. It has no
third-party runtime dependencies and keeps its state on the local Mac.

## Requirements

- macOS 14 or newer
- Xcode or the matching Command Line Tools with the macOS SDK

The built binary targets the architecture of the Mac that runs the build
script. Build separately for each architecture you intend to support.

## Build and run

From the repository root:

```bash
zsh scripts/build-app.sh
open dist/刷新率开关.app
```

The app is an ad-hoc signed local build. macOS may ask for confirmation the
first time it is opened. The generated application is under `dist/`, which is
ignored by Git; attach release builds to a tagged GitHub release instead of
committing them.

## Use

1. Open the app. A display icon appears in the menu bar.
2. Open its menu to see the active display and the refresh rates reported by
   macOS.
3. Select a rate. The choice applies to the current display configuration.

Available choices depend on the display, cable, adapter, macOS version, and
current resolution. A rate that is not offered by the system is not
synthesized by this utility.

## Privacy

The utility reads display capabilities through system frameworks and changes
the selected refresh rate through CoreGraphics. It does not include analytics,
network requests, accounts, or telemetry.

## Verification

Check the source without producing a binary:

```bash
xcrun --sdk macosx swiftc -typecheck \
  -swift-version 5 \
  -framework AppKit -framework CoreGraphics -framework CoreVideo \
  Sources/RefreshSwitch/main.swift
```

macOS 15 and newer emit deprecation warnings for some CoreVideo display-link
APIs used by this initial version. They are warnings in the tested SDK, not a
reported build failure.

## Status

This is the initial public release, version 1.0.0. Display-control behavior
has been build-tested on macOS; it requires testing on each specific display
and adapter combination.

## License

MIT. See [LICENSE](LICENSE).
