# SiliconScope

An Apple Silicon performance observatory for the macOS menu bar. Free and open source (MIT).

- Live CPU (P-cores vs E-cores), GPU, memory pressure, swap, system power, thermal state
- Per-process CPU, memory footprint, energy, GPU and wakeups
- 30 days of local history with charts (1 h · 6 h · 24 h · 7 d · 30 d) and CSV export
- Desktop widgets
- No network access, no telemetry, no admin rights

Requires an Apple Silicon Mac running macOS 14 or later.

## Build

Needs Xcode installed (the Command Line Tools alone lack SwiftUI's macro plugins).

```bash
./build.sh
open build/SiliconScope.app
```

For a distributable build, pass a Developer ID identity (hardened runtime is enabled automatically), then notarize:

```bash
SIGN_ID="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

## Installer (DMG)

```bash
./dmg.sh    # → dist/SiliconScope-<version>-AppleSilicon.dmg (app + Applications shortcut + install notes)
```

Local builds are ad-hoc signed, so on another Mac Gatekeeper requires *System Settings → Privacy & Security →
Open Anyway* on first launch (explained in the bundled "How to Install.txt"). For public releases, sign with a
Developer ID and notarize:

```bash
SIGN_ID="Developer ID Application: Your Name (TEAMID)" ./dmg.sh
xcrun notarytool submit dist/SiliconScope-*.dmg --keychain-profile <profile> --wait
xcrun stapler staple dist/SiliconScope-*.dmg
```

## Developer tools

```bash
.build/release/SiliconScope --probe              # print raw samples for ~10 s
.build/release/SiliconScope --render ./shots     # render popover + history to PNG
SILICONSCOPE_DEBUG_POWER=1 .build/release/SiliconScope --probe   # list IOReport energy channels
.build/release/SiliconScope --headless           # engine only, for overhead measurements
open --env SILICONSCOPE_SELFTEST=/tmp/ss build/SiliconScope.app  # UI smoke test: snapshots popover + windows, then quits
```

History lives in `~/Library/Application Support/SiliconScope/history.sqlite`.

## Layout

| Path | Purpose |
|---|---|
| `Sources/SiliconScopeCore` | Samplers (CPU, memory, GPU, power, processes), metrics engine, GRDB history store |
| `Sources/SMCBridge` | C bridge to the AppleSMC user client |
| `Sources/SiliconScopeShared` | Widget snapshot model shared with the extension |
| `Sources/SiliconScope` | SwiftUI menu-bar app, history window, settings |
| `Sources/SiliconScopeWidget` | WidgetKit extension |
| `docs/SPEC.md` | Product and technical spec, metric sources, roadmap |

See [docs/SPEC.md](docs/SPEC.md) for how every metric is measured.
