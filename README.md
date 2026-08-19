# Flowy

A tiny, local-first Pomodoro timer for macOS.

Flowy lives in the menu bar, stays out of the way, and gives you just enough visual feedback to keep moving: a compact countdown pill, a progress fill for the current session, and a daily productivity goal tracker.

This is an early-stage personal productivity app, built in public as a native macOS project. The goal is simple: make a focus timer that feels calm, private, and pleasant enough to use every day.

## What It Does Today

- Native macOS menu bar timer
- Compact pill-style countdown with progress fill
- Matte green focus state with a subtle stamped edge
- Matte yellow break state
- System-colored paused state
- Start and pause focus sessions
- Automatic short breaks after focus sessions
- Four-dot Pomodoro set indicator for the standard 4 focus cycles
- Skip break when currently on a break
- `No Break No Gain` mode to disable breaks and keep focus cycles rolling
- Reset current focus session
- Auto-pause focus sessions after 5 minutes without keyboard or mouse activity
- Local notifications with a soft chime when focus or break ends
- Local timer restore across app rebuilds/restarts
- Fresh daily reset for the timer and task list
- Completed focus sessions saved locally
- Local task list with per-task focus time allocation
- Lightweight subtasks under each task
- Task-level GitHub and Jira links with custom display titles
- Remove tasks directly from the menu
- Complete a task to strike it through and assign elapsed focus time
- Correct a task's elapsed time directly from the menu
- Rebalance spilled time by moving minutes between tasks
- Copy only task lines to the clipboard
- XLSX export for daily task tracking
- Automatic daily XLSX safety export before task timings reset
- Daily productivity goal tracker with 15 dots for reaching 370 completed focus minutes
- Next Win prompt for the next productivity milestone
- End-of-shift ETA for reaching the daily goal
- Public-repo safety checks for obvious secrets

## Why Flowy?

Most Pomodoro apps either become dashboards or try to manage your whole life. Flowy is intentionally smaller. It is meant to be the thing you glance at in the menu bar, click when needed, and otherwise forget about while you work.

The design direction is:

- Quiet by default
- Fast to start
- No account required
- No cloud dependency
- Local data first
- No keylogging or activity tracking beyond aggregate macOS idle time
- Native macOS feel

## Screens and Feel

The menu bar item is the main interface. When a session is running, the pill fills from left to right. Focus sessions use matte green, breaks use matte yellow, and paused sessions fall back to system colors with a light edge so the timer still feels present without shouting.

The menu includes:

- Current Pomodoro timer
- Pomodoro set progress, shown as four subtle dots
- Next Win milestone prompt
- End-of-shift ETA
- Daily productivity progress, shown as dots for the focus blocks needed to reach 370 minutes
- Task list with subtasks, links, completion, and time assignment controls
- Clipboard copy for task-only lines
- Daily task tracking export to `.xlsx`
- Spotify-style timer controls for start, pause, continue, reset, and break skipping
- iPhone-style `No Break, No Gain` switch
- Quit

## Local Data

Flowy stores timer state and completed focus sessions locally at:

```text
~/Library/Application Support/Flowy/state.json
```

That file lives outside the repository. Rebuilding the app keeps your current timer and history without adding personal data to Git.

At the start of a new calendar day, Flowy automatically writes the previous day's task tracking export to:

```text
~/Downloads/Flowy Exports/
```

Then it resets the current timer back to a fresh paused focus session. Unfinished tasks carry into the new day with their tracked time reset to zero, while completed tasks drop off the active list. Historical completed focus sessions stay stored locally for daily stats.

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
