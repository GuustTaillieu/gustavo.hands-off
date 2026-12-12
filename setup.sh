#!/usr/bin/env bash
# First-run setup for gustavo.hands-off:
# Creates an isolated Python venv and downloads MediaPipe's official landmark
# models (~17 MB total) with SHA-256 verification into ~/.local/share/hands-off.

set -euo pipefail

DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/hands-off"
VENV_DIR="$DATA_DIR/.venv"
MODELS_DIR="$DATA_DIR/models"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/hands-off"

mkdir -p "$MODELS_DIR" "$STATE_DIR"

# 1. Create isolated Python virtual environment and install dependencies
if [[ ! -x "$VENV_DIR/bin/python" ]] || ! "$VENV_DIR/bin/python" -c "import mediapipe, cv2, numpy" >/dev/null 2>&1; then
  if command -v uv >/dev/null 2>&1; then
    uv venv "$VENV_DIR" --python 3.12 2>/dev/null || uv venv "$VENV_DIR"
    uv pip install --python "$VENV_DIR/bin/python" mediapipe opencv-python-headless numpy
  elif command -v python3 >/dev/null 2>&1; then
    python3 -m venv "$VENV_DIR"
    "$VENV_DIR/bin/pip" install --upgrade pip
    "$VENV_DIR/bin/pip" install mediapipe opencv-python-headless numpy
  else
    echo "hands-off setup: neither uv nor python3 found on PATH" >&2
    exit 1
  fi
fi

# 2. Download official MediaPipe .task models with fixed HTTPS URLs, size caps, and SHA-256 verification
download_model() {
  local name="$1"
  local url="$2"
  local expected_sha="$3"
  local dest="$MODELS_DIR/$name"

  if [[ -f "$dest" ]]; then
    local actual_sha
    actual_sha=$(sha256sum "$dest" | awk '{print $1}')
    if [[ "$actual_sha" == "$expected_sha" ]]; then
      return 0
    fi
  fi

  local tmp="${dest}.tmp.$$"
  trap 'rm -f "$tmp"' RETURN
  curl -fsSL --proto '=https' --tlsv1.2 --max-time 90 --max-filesize 20971520 \
    -o "$tmp" "$url"

  local actual_sha
  actual_sha=$(sha256sum "$tmp" | awk '{print $1}')
  if [[ "$actual_sha" != "$expected_sha" ]]; then
    echo "hands-off setup: checksum mismatch for $name (got $actual_sha, expected $expected_sha)" >&2
    rm -f "$tmp"
    exit 1
  fi

  mv -f "$tmp" "$dest"
}

download_model \
  "hand_landmarker.task" \
  "https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task" \
  "fbc2a30080c3c557093b5ddfc334698132eb341044ccee322ccf8bcf3607cde1"

download_model \
  "face_landmarker.task" \
  "https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task" \
  "64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff"

download_model \
  "pose_landmarker_lite.task" \
  "https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task" \
  "59929e1d1ee95287735ddd833b19cf4ac46d29bc7afddbbf6753c459690d574a"

echo "hands-off setup complete."
