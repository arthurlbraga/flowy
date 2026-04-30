# Flowy

A tiny, local-first Pomodoro timer for macOS.

Flowy lives in the menu bar, stays out of the way, and gives you just enough visual feedback to keep moving: a compact countdown pill, a progress fill for the current session, and a daily productivity goal tracker.

This is an early-stage personal productivity app, built in public as a native macOS project. The goal is simple: make a focus timer that feels calm, private, and pleasant enough to use every day.

## What It Does Today

- Native macOS menu bar timer
- Compact pill-style countdown with progress fill
- Matte green running state with a subtle stamped edge
- System-colored paused state
- Start and pause focus sessions
- Automatic short breaks after focus sessions
- Skip break when currently on a break
- Reset current focus session
- Local notifications when focus or break ends
- Local timer restore across app rebuilds/restarts
- Completed focus sessions saved locally
- Daily productivity goal tracker set to 370 minutes
- Public-repo safety checks for obvious secrets

## Why Flowy?

Most Pomodoro apps either become dashboards or try to manage your whole life. Flowy is intentionally smaller. It is meant to be the thing you glance at in the menu bar, click when needed, and otherwise forget about while you work.

The design direction is:

- Quiet by default
- Fast to start
- No account required
- No cloud dependency
- Local data first
- Native macOS feel

## Screens and Feel

The menu bar item is the main interface. When a session is running, the pill fills from left to right. When paused, it falls back to system colors and keeps a light edge so it still feels present without shouting.

The menu includes:

- Current Pomodoro timer
- Daily productivity progress, currently `0 / 370m`
- Start/Pause
- Skip Break, only while on a break
- Reset Focus
- Quit

## Local Data

Flowy stores timer state and completed focus sessions locally at:

```text
~/Library/Application Support/Flowy/state.json
```

That file lives outside the repository. Rebuilding the app keeps your current timer and history without adding personal data to Git.

## Requirements

- macOS 13 or newer
- Swift 6 toolchain, usually installed with Xcode

If Xcode has just been installed, select it once:

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

## Run From Source

```sh
swift run Flowy
```

## Build a Local App Bundle

```sh
chmod +x scripts/build-app.sh
./scripts/build-app.sh
open .build/Flowy.app
```

No App Store install is needed for local testing.

## Public Repo Safety

This repository is intended to be public. Do not commit credentials, private keys, provisioning profiles, signing certificates, analytics tokens, or local `.env` files.

Run the local secret check before pushing:

```sh
./scripts/check-secrets.sh
```

The same check also runs in GitHub Actions on pushes to `main` and pull requests.

## Roadmap

Flowy is intentionally small right now. Future milestones may include:

- Custom focus and break durations
- Configurable daily goal
- Daily, weekly, and monthly statistics
- Session titles and tags
- CSV export
- Better app packaging and signing
- Preferences window
- Optional app and web blocking
- Commitment mode
- Calendar integration
- Widgets or Shortcuts support

## Status

Early MVP. Usable locally, still evolving quickly.

The current priority is making the core loop feel good before adding heavier productivity features.
