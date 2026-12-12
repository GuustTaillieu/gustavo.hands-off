# Hands Off (`gustavo.hands-off`)

A lightweight, 100% local [Omarchy](https://omarchy.org) shell plugin that helps you break nail-biting and face/nose-touching habits.

It quietly monitors your webcam using Google MediaPipe's on-device landmark models (`HandLandmarker`, `FaceLandmarker`, and a `PoseLandmarker` fallback for side-profile dual-monitor setups). When it notices your fingers lingering near your mouth, nose, or face, it dims all screens with a gentle deterrent overlay so you become conscious of the habit and put your hands back down.

## Features

- **100% Local & Private** — Runs completely on-device with no cloud calls and no frames saved to disk.
- **Ultra-Low CPU Usage** — Uses hand-first gating (only runs the face model when a hand actually enters the frame) at ~2 FPS (~0.6% total CPU on a modern laptop; 0% CPU with the camera released when paused).
- **Multi-Screen Deterrent Overlay** — Covers all connected monitors with a theme-aware Omarchy overlay and a configurable friction lock (2–10s, default 4s) plus live feedback (`Hand still near face` → `Hands are down`). Includes a **Snooze 15m** button and **Shift+Esc** emergency bypass so you are never trapped.
- **Smart Auto-Pause**
  - **Charger only** (on by default): Automatically releases the webcam when unplugged to save battery.
  - **Auto-pause in calls** (on by default): Automatically releases the webcam whenever another app opens *any* `/dev/video*` camera (including external USB webcams) or opens a live call/browser microphone stream.
  - **Screen lock**: Releases the webcam immediately when the session locks.
- **Dual-Camera Friendly** — Automatically prefers your built-in laptop webcam (even if `/dev/video*` indices shift) and lets you cycle cameras from the popup.
- **Native Omarchy Bar Widget & Popup** — Follows your active Omarchy theme, animations (`omarchy toggle animations`), and language.

## Requirements

- Omarchy with `omarchy-shell`
- A V4L2 webcam (`/dev/video*`)
- `uv` (recommended) or `python3` with `venv`, plus `curl` and `sha256sum`

## Installation

Install directly from GitHub with the Omarchy CLI:

```bash
omarchy plugin add https://github.com/GuustTaillieu/gustavo.hands-off.git --enable
```

Or via SSH:

```bash
omarchy plugin add git@github.com:GuustTaillieu/gustavo.hands-off.git --enable
```

### What happens on first run

When enabled for the first time, the plugin automatically runs [`setup.sh`](setup.sh) in the background (the bar widget shows `Setting up models…`):

1. Creates an isolated Python virtual environment in `~/.local/share/hands-off/.venv` with `mediapipe`, `opencv-python-headless`, and `numpy`.
2. Downloads the 3 official MediaPipe `.task` landmark models (~17 MB total) from `storage.googleapis.com` into `~/.local/share/hands-off/models/` and verifies their SHA-256 checksums.

If you prefer to run setup manually in a terminal first:

```bash
~/.config/omarchy/plugins/gustavo.hands-off/setup.sh
```

## Usage

- **Left-click** the bar icon (`󱠱`) to open the popup card:
  - View your **Clean streak** and **Today's catches** (with reset button).
  - **Pause / Resume**, **Snooze 15m**, or **Test** the deterrent overlay.
  - Switch between **Face & Nails** and **Nails Only** mode.
  - Adjust **Sensitivity** (`Low` / `Normal` / `High`) and **Overlay lock** duration (`2s`–`10s`).
  - Toggle **Charger only** and **Auto-pause in calls**, or switch **Camera**.
- **Right-click** the bar icon to quickly toggle Pause / Resume.
- **CLI / IPC** (useful for keybindings):
  ```bash
  omarchy-shell hands-off status
  omarchy-shell hands-off toggle
  omarchy-shell hands-off pause 15
  omarchy-shell hands-off resume
  omarchy-shell hands-off testOverlay
  ```

## Clean Removal

Remove the plugin the standard Omarchy way — either from the **Omarchy menu → Remove plugin** or via CLI:

```bash
omarchy plugin remove gustavo.hands-off
```

When removed while enabled, the plugin automatically detects that its folder was deleted and cleanly wipes all external runtime data, downloaded models, state, and config:

- `~/.local/share/hands-off/` (Python venv + MediaPipe models)
- `~/.local/state/hands-off/` (live state + daily stats)
- `~/.config/omarchy/hands-off.json` (settings)

*(If you disabled the plugin first and removed it later, you can run `~/.config/omarchy/plugins/gustavo.hands-off/uninstall.sh --all` before removing, or delete those three paths directly.)*

## Development & Tests

Validate the plugin manifest and run the geometry & UI-safety tests:

```bash
omarchy plugin validate ~/.config/omarchy/plugins/gustavo.hands-off
~/.local/share/hands-off/.venv/bin/python -m unittest discover -s ~/.config/omarchy/plugins/gustavo.hands-off -p "test_*.py" -v
```

Preview bar widget states without touching your live bar:

```bash
omarchy agent look plugin ~/.config/omarchy/plugins/gustavo.hands-off --set previewState=watching --set previewCount=0
omarchy agent look plugin ~/.config/omarchy/plugins/gustavo.hands-off --set previewState=alert --set previewCount=3 --set previewHandsNear=true
omarchy agent look plugin ~/.config/omarchy/plugins/gustavo.hands-off --set previewState=paused_battery
```

## License

MIT — see [LICENSE](LICENSE).
