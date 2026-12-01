# ☕ Caffeinated

A tiny coffee-themed macOS menu bar app that keeps your Mac awake using `caffeinate -dis`
(prevents display, idle, and system sleep) — for a set time or until you stop it.

## Features

- Lives in the menu bar (no Dock icon). The cup fills in while your Mac is being kept awake.
- Click the cup for a small popover:
  - Presets: **Espresso** 15m · **Cortado** 30m · **Latte** 1h · **Cappuccino** 2h · **French Press** 4h · **Cold Brew** 8h
  - **Bottomless Cup** — stay awake until you stop it
  - **Custom pour** — type `45`, `90m`, `2h`, `1h30m`, or `1:30`
  - Countdown ring with time remaining and end time
- Optional countdown next to the menu bar icon, and Open at Login.
- Light and dark mode.
- Quitting stops `caffeinate`, and `caffeinate` also exits by itself if the app crashes (`-w <pid>`), so your Mac never gets stuck awake.

## Build

Requires macOS 13+ and the Xcode command line tools (`xcode-select --install`).

```bash
./build.sh            # builds build/Caffeinated.app (universal: Apple silicon + Intel)
./build.sh --install  # also copies it to ~/Applications and launches it
```

## Layout

- `Sources/main.swift` — the whole app (AppKit status item + SwiftUI popover)
- `Tools/make_icon.swift` — draws the app icon at build time
- `build.sh` — compiles, bundles, ad-hoc signs
