#!/usr/bin/env python3
"""Lightweight local camera watcher for Hands Off Omarchy shell plugin.

Uses MediaPipe Face + Hand Landmarker (with Pose Landmarker fallback for steep
side-profile angles) to detect nail biting and nose/face touching at ~2 FPS.
Emits newline-delimited JSON status/alert events on stdout.
"""

from __future__ import annotations

import glob
import json
import math
import os
import re
import signal
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

# Suppress verbose C++/TFLite logging before importing mediapipe/cv2.
os.environ.setdefault("GLOG_minloglevel", "3")
os.environ.setdefault("TF_CPP_MIN_LOG_LEVEL", "3")
os.environ.setdefault("OPENCV_LOG_LEVEL", "ERROR")

import cv2
import mediapipe as mp
import numpy as np
from mediapipe.tasks import python as mp_python
from mediapipe.tasks.python import vision

CONFIG_PATH = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config")) / "omarchy" / "hands-off.json"
MODELS_DIR = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local" / "share")) / "hands-off" / "models"

DEFAULT_CONFIG: dict[str, Any] = {
    "enabled": True,
    "pausedUntil": 0,
    "sessionLocked": False,
    "chargerOnly": True,
    "pauseOnCall": True,
    "trackMode": "all",  # "all" | "mouth"
    "sensitivity": "normal",  # "low" | "normal" | "high"
    "camera": "auto",  # "auto" | "/dev/videoX"
    "overlaySeconds": 4,
    "cooldownSeconds": 12,
}

# FaceLandmarker 468-point indices
MOUTH_INDICES = (0, 13, 14, 17, 61, 78, 291, 308, 37, 267, 84, 314)
NOSE_INDICES = (1, 2, 4, 5, 6, 19, 94, 98, 168, 327)
FACE_OUTLINE_INDICES = (
    10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288,
    397, 365, 379, 378, 400, 377, 152, 148, 176, 149, 150, 136,
    172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67, 109,
)
# HandLandmarker 21-point indices (tips + distal joints)
FINGER_POINTS = (4, 8, 12, 16, 20, 3, 7, 11, 15, 19)

# PoseLandmarker 33-point indices (fallback for steep side profiles)
POSE_NOSE = 0
POSE_LEFT_EYE = 2
POSE_RIGHT_EYE = 5
POSE_LEFT_EAR = 7
POSE_RIGHT_EAR = 8
POSE_MOUTH_LEFT = 9
POSE_MOUTH_RIGHT = 10
POSE_LEFT_SHOULDER = 11
POSE_RIGHT_SHOULDER = 12
POSE_HAND_POINTS = (17, 18, 19, 20, 21, 22)

CALL_APP_RE = re.compile(
    r"(zoom|discord|vesktop|teams|slack|meet|skype|telegram|signal|"
    r"obs|webrtc|chromium|chrome|firefox|brave|vivaldi|opera|zen|librewolf|"
    r"edge|jitsi|whereby|around|gather)",
    re.IGNORECASE,
)

BUILTIN_CAM_RE = re.compile(
    r"(integrated|built[- ]?in|internal|laptop|chicony|sunplus|realtek|easycamera)",
    re.IGNORECASE,
)

SENSITIVITY_PRESETS = {
    "low": {"mouth": 0.23, "nose": 0.21, "face_pad": 0.04, "dwell": 1.8},
    "normal": {"mouth": 0.29, "nose": 0.26, "face_pad": 0.08, "dwell": 1.2},
    "high": {"mouth": 0.35, "nose": 0.32, "face_pad": 0.14, "dwell": 0.7},
}


@dataclass
class DetectionResult:
    near: bool = False
    zone: str = ""  # "mouth" | "nose" | "face" | ""
    face_visible: bool = False
    hands_visible: bool = False
    min_ratio: float = 9.9


def emit(payload: dict[str, Any]) -> None:
    try:
        sys.stdout.write(json.dumps(payload, separators=(",", ":")) + "\n")
        sys.stdout.flush()
    except BrokenPipeError:
        sys.exit(0)


def read_config(path: Path = CONFIG_PATH) -> dict[str, Any]:
    cfg = dict(DEFAULT_CONFIG)
    try:
        raw = path.read_text(encoding="utf-8")
        if len(raw) > 65536:
            return cfg
        parsed = json.loads(raw)
        if not isinstance(parsed, dict):
            return cfg
        cfg["enabled"] = bool(parsed.get("enabled", cfg["enabled"]))
        cfg["pausedUntil"] = float(parsed.get("pausedUntil", 0) or 0)
        cfg["sessionLocked"] = bool(parsed.get("sessionLocked", False))
        cfg["chargerOnly"] = bool(parsed.get("chargerOnly", True))
        cfg["pauseOnCall"] = bool(parsed.get("pauseOnCall", True))
        mode = str(parsed.get("trackMode", "all"))
        cfg["trackMode"] = mode if mode in ("all", "mouth") else "all"
        sens = str(parsed.get("sensitivity", "normal"))
        cfg["sensitivity"] = sens if sens in SENSITIVITY_PRESETS else "normal"
        cam = str(parsed.get("camera", "auto"))[:64]
        if cam == "auto" or re.fullmatch(r"/dev/video\d+", cam):
            cfg["camera"] = cam
        cfg["overlaySeconds"] = max(2, min(15, int(parsed.get("overlaySeconds", 4))))
        cfg["cooldownSeconds"] = max(5, min(60, int(parsed.get("cooldownSeconds", 12))))
    except (OSError, ValueError, TypeError):
        pass
    return cfg


def is_on_charger() -> bool:
    """Return True if AC/Mains power is online (or on desktop without Mains sysfs)."""
    supplies = glob.glob("/sys/class/power_supply/*")
    found_mains = False
    for sup in supplies:
        try:
            ptype = Path(sup, "type").read_text(encoding="utf-8").strip()
            if ptype == "Mains":
                found_mains = True
                online = Path(sup, "online").read_text(encoding="utf-8").strip()
                if online == "1":
                    return True
        except OSError:
            continue
    return not found_mains


def discover_cameras() -> list[dict[str, str]]:
    """List video capture nodes (index == 0 per physical camera)."""
    cameras: list[dict[str, str]] = []
    nodes = sorted(
        glob.glob("/sys/class/video4linux/video*"),
        key=lambda p: int(re.sub(r"\D", "", os.path.basename(p)) or "999"),
    )
    for node in nodes:
        name_file = Path(node, "name")
        index_file = Path(node, "index")
        try:
            idx = int(index_file.read_text(encoding="utf-8").strip())
            if idx != 0:
                continue  # skip metadata companion nodes (e.g. video1, video3)
            raw_name = name_file.read_text(encoding="utf-8").strip()
        except (OSError, ValueError):
            continue
        dev = f"/dev/{os.path.basename(node)}"
        if not os.path.exists(dev):
            continue
        # Clean duplicate vendor prefix like "Integrated Camera: Integrated C"
        # without breaking USB IDs like "UVC Camera (046d:081b)".
        clean_name = raw_name.split(": ")[0].strip() if ": " in raw_name else raw_name
        cameras.append({
            "device": dev,
            "name": clean_name[:48],
            "builtin": bool(BUILTIN_CAM_RE.search(raw_name)),
        })
    return cameras


def select_camera(cameras: list[dict[str, str]], requested: str) -> str:
    if requested != "auto":
        for cam in cameras:
            if cam["device"] == requested:
                return requested
        if os.path.exists(requested):
            return requested
    for cam in cameras:
        if cam.get("builtin"):
            return cam["device"]
    return cameras[0]["device"] if cameras else "/dev/video0"


def other_process_using_camera(own_pid: int) -> bool:
    """Return True if any other readable process holds any /dev/video* open."""
    for entry in os.scandir("/proc"):
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        if pid == own_pid:
            continue
        fd_dir = f"/proc/{pid}/fd"
        try:
            for fd in os.scandir(fd_dir):
                try:
                    target = os.readlink(fd.path)
                    if target.startswith("/dev/video"):
                        return True
                except OSError:
                    continue
        except OSError:
            continue
    return False


def call_audio_active() -> bool:
    """Return True if a browser/call app currently has a live microphone stream."""
    try:
        proc = subprocess.run(
            ["pactl", "list", "source-outputs"],
            capture_output=True,
            text=True,
            timeout=1.0,
            check=False,
        )
        if proc.returncode != 0 or not proc.stdout:
            return False
        blocks = proc.stdout.split("Source Output #")
        for block in blocks[1:]:
            if "Corked: yes" in block:
                continue
            # Ignore monitor-only / loopback / speech-to-text streams
            if "voxtype" in block.lower():
                continue
            for line in block.splitlines():
                if "application.name" in line or "application.process.binary" in line:
                    if CALL_APP_RE.search(line):
                        return True
    except (OSError, subprocess.SubprocessError):
        return False
    return False


def _pt_dist(a: tuple[float, float], b: tuple[float, float]) -> float:
    return math.hypot(a[0] - b[0], a[1] - b[1])


def _centroid(points: list[tuple[float, float]]) -> tuple[float, float]:
    n = len(points)
    return (sum(p[0] for p in points) / n, sum(p[1] for p in points) / n)


def evaluate_landmarks(
    face_landmarks: list[Any] | None,
    hand_landmarks_list: list[list[Any]] | None,
    pose_landmarks: list[Any] | None,
    aspect: float,
    track_mode: str,
    sensitivity: str,
) -> DetectionResult:
    """Pure geometry check: determine if fingertips are near mouth/nose/face.

    All coordinates are scaled by `aspect = width / height` on X so distances
    are isotropic in pixel-equivalent normalized units.
    """
    preset = SENSITIVITY_PRESETS.get(sensitivity, SENSITIVITY_PRESETS["normal"])
    res = DetectionResult()

    def to_xy(lm: Any) -> tuple[float, float]:
        return (float(lm.x) * aspect, float(lm.y))

    finger_pts: list[tuple[float, float]] = []
    if hand_landmarks_list:
        res.hands_visible = True
        for hand in hand_landmarks_list:
            for idx in FINGER_POINTS:
                if idx < len(hand):
                    finger_pts.append(to_xy(hand[idx]))

    # Primary path: FaceLandmarker detected face
    if face_landmarks and len(face_landmarks) >= 455:
        res.face_visible = True
        outline = [to_xy(face_landmarks[i]) for i in FACE_OUTLINE_INDICES]
        xs = [p[0] for p in outline]
        ys = [p[1] for p in outline]
        min_x, max_x = min(xs), max(xs)
        min_y, max_y = min(ys), max(ys)
        face_w = max(0.04, max_x - min_x)
        face_h = max(0.05, max_y - min_y)
        scale = max(0.06, min(0.95, max(face_w, face_h)))

        mouth_pts = [to_xy(face_landmarks[i]) for i in MOUTH_INDICES]
        nose_pts = [to_xy(face_landmarks[i]) for i in NOSE_INDICES]
        mouth_center = _centroid(mouth_pts)
        nose_center = _centroid(nose_pts)
        face_center = ((min_x + max_x) * 0.5, (min_y + max_y) * 0.5)
        rx = face_w * 0.5 + scale * preset["face_pad"]
        ry = face_h * 0.5 + scale * preset["face_pad"]

        # If HandLandmarker didn't see hands (e.g., heavily occluded against face),
        # supplement with visible pose hand landmarks if available.
        if not finger_pts and pose_landmarks and len(pose_landmarks) >= 23:
            for idx in POSE_HAND_POINTS:
                lm = pose_landmarks[idx]
                if getattr(lm, "visibility", 1.0) >= 0.45:
                    finger_pts.append(to_xy(lm))
                    res.hands_visible = True

        if not finger_pts:
            return res

        best_mouth = min(_pt_dist(fp, mouth_center) / scale for fp in finger_pts)
        best_nose = min(_pt_dist(fp, nose_center) / scale for fp in finger_pts)
        res.min_ratio = min(best_mouth, best_nose)

        if best_mouth <= preset["mouth"]:
            res.near = True
            res.zone = "mouth"
            return res

        if track_mode == "all":
            if best_nose <= preset["nose"]:
                res.near = True
                res.zone = "nose"
                return res
            for fp in finger_pts:
                nx = (fp[0] - face_center[0]) / max(0.01, rx)
                ny = (fp[1] - face_center[1]) / max(0.01, ry)
                if nx * nx + ny * ny <= 1.0:
                    res.near = True
                    res.zone = "face"
                    return res
        return res

    # Fallback path: steep side profile via PoseLandmarker
    if pose_landmarks and len(pose_landmarks) >= 23:
        nose_lm = pose_landmarks[POSE_NOSE]
        ml_lm = pose_landmarks[POSE_MOUTH_LEFT]
        mr_lm = pose_landmarks[POSE_MOUTH_RIGHT]
        if getattr(nose_lm, "visibility", 0.0) < 0.4:
            return res
        res.face_visible = True
        nose_pt = to_xy(nose_lm)
        mouth_pt = _centroid([to_xy(ml_lm), to_xy(mr_lm)])

        # Estimate head scale from ears/shoulders/nose-mouth
        scales = [_pt_dist(nose_pt, mouth_pt) * 3.4]
        le, re_lm = pose_landmarks[POSE_LEFT_EAR], pose_landmarks[POSE_RIGHT_EAR]
        if getattr(le, "visibility", 0.0) > 0.35 and getattr(re_lm, "visibility", 0.0) > 0.35:
            scales.append(_pt_dist(to_xy(le), to_xy(re_lm)) * 1.15)
        ls, rs = pose_landmarks[POSE_LEFT_SHOULDER], pose_landmarks[POSE_RIGHT_SHOULDER]
        if getattr(ls, "visibility", 0.0) > 0.35 and getattr(rs, "visibility", 0.0) > 0.35:
            scales.append(_pt_dist(to_xy(ls), to_xy(rs)) * 0.50)
        scale = max(0.08, min(0.90, max(scales)))

        if not finger_pts:
            for idx in POSE_HAND_POINTS:
                lm = pose_landmarks[idx]
                if getattr(lm, "visibility", 0.0) >= 0.45:
                    finger_pts.append(to_xy(lm))
                    res.hands_visible = True

        if not finger_pts:
            return res

        best_mouth = min(_pt_dist(fp, mouth_pt) / scale for fp in finger_pts)
        best_nose = min(_pt_dist(fp, nose_pt) / scale for fp in finger_pts)
        res.min_ratio = min(best_mouth, best_nose)

        if best_mouth <= preset["mouth"] * 1.1:
            res.near = True
            res.zone = "mouth"
            return res
        if track_mode == "all" and best_nose <= preset["nose"] * 1.1:
            res.near = True
            res.zone = "nose"
            return res

    return res


class HandsOffWatcher:
    def __init__(self) -> None:
        self.running = True
        self.cap: cv2.VideoCapture | None = None
        self.active_device: str = ""
        self.cameras: list[dict[str, str]] = []
        self.last_cam_scan: float = 0.0
        self.last_audio_check: float = 0.0
        self.audio_in_call: bool = False

        self.hand_detector: vision.HandLandmarker | None = None
        self.face_detector: vision.FaceLandmarker | None = None
        self.pose_detector: vision.PoseLandmarker | None = None

        self.near_since: float | None = None
        self.missed_frames: int = 0
        self.cooldown_until: float = 0.0
        self.alert_active: bool = False
        self.last_state: str = ""
        self.last_hands_near: bool = False
        self.last_zone: str = ""
        self.last_emit: float = 0.0

    def init_models(self) -> None:
        if self.hand_detector is not None:
            return
        hand_path = MODELS_DIR / "hand_landmarker.task"
        face_path = MODELS_DIR / "face_landmarker.task"
        pose_path = MODELS_DIR / "pose_landmarker_lite.task"
        for p in (hand_path, face_path, pose_path):
            if not p.exists():
                raise FileNotFoundError(f"Missing model file: {p}")

        self.hand_detector = vision.HandLandmarker.create_from_options(
            vision.HandLandmarkerOptions(
                base_options=mp_python.BaseOptions(model_asset_path=str(hand_path)),
                num_hands=2,
                min_hand_detection_confidence=0.30,
                min_hand_presence_confidence=0.30,
                min_tracking_confidence=0.30,
            )
        )
        self.face_detector = vision.FaceLandmarker.create_from_options(
            vision.FaceLandmarkerOptions(
                base_options=mp_python.BaseOptions(model_asset_path=str(face_path)),
                num_faces=1,
                min_face_detection_confidence=0.30,
                min_face_presence_confidence=0.30,
                min_tracking_confidence=0.30,
            )
        )

    def ensure_pose_detector(self) -> vision.PoseLandmarker:
        if self.pose_detector is None:
            pose_path = MODELS_DIR / "pose_landmarker_lite.task"
            self.pose_detector = vision.PoseLandmarker.create_from_options(
                vision.PoseLandmarkerOptions(
                    base_options=mp_python.BaseOptions(model_asset_path=str(pose_path)),
                    num_poses=1,
                    min_pose_detection_confidence=0.35,
                    min_pose_presence_confidence=0.35,
                    min_tracking_confidence=0.35,
                )
            )
        return self.pose_detector

    def release_camera(self) -> None:
        if self.cap is not None:
            try:
                self.cap.release()
            except Exception:
                pass
            self.cap = None
            self.active_device = ""

    def open_camera(self, device: str) -> bool:
        if self.cap is not None and self.active_device == device and self.cap.isOpened():
            return True
        self.release_camera()
        cap = cv2.VideoCapture(device, cv2.CAP_V4L2)
        if not cap.isOpened():
            cap.release()
            return False
        # Low resolution + minimal buffer keeps latency & CPU tiny
        cap.set(cv2.CAP_PROP_FRAME_WIDTH, 320)
        cap.set(cv2.CAP_PROP_FRAME_HEIGHT, 240)
        cap.set(cv2.CAP_PROP_FPS, 15)
        cap.set(cv2.CAP_PROP_BUFFERSIZE, 1)
        self.cap = cap
        self.active_device = device
        return True

    def close(self) -> None:
        self.release_camera()
        for det in (self.hand_detector, self.face_detector, self.pose_detector):
            if det is not None:
                try:
                    det.close()
                except Exception:
                    pass

    def emit_status(
        self,
        state: str,
        *,
        hands_near: bool = False,
        zone: str = "",
        face_visible: bool = False,
        alert: bool = False,
        error: str = "",
        force: bool = False,
    ) -> None:
        now = time.time()
        changed = (
            state != self.last_state
            or hands_near != self.last_hands_near
            or zone != self.last_zone
        )
        if not force and not changed and not alert and (now - self.last_emit) < 4.0:
            return
        self.last_state = state
        self.last_hands_near = hands_near
        self.last_zone = zone
        self.last_emit = now
        emit({
            "event": "alert" if alert else "status",
            "state": state,
            "handsNear": hands_near,
            "zone": zone,
            "faceVisible": face_visible,
            "activeCamera": self.active_device,
            "cameras": self.cameras,
            "error": error,
            "ts": round(now, 2),
        })

    def run(self) -> None:
        own_pid = os.getpid()
        self.cameras = discover_cameras()
        self.last_cam_scan = time.time()
        self.emit_status("starting", force=True)

        try:
            self.init_models()
        except Exception as exc:
            self.emit_status("error", error=str(exc), force=True)
            return

        while self.running:
            now = time.time()
            cfg = read_config()

            if now - self.last_cam_scan >= 15.0:
                self.cameras = discover_cameras()
                self.last_cam_scan = now

            # Check pause conditions in priority order
            pause_reason = ""
            if cfg["sessionLocked"]:
                pause_reason = "paused_locked"
            elif not cfg["enabled"] or now < cfg["pausedUntil"]:
                pause_reason = "paused"
            elif cfg["chargerOnly"] and not is_on_charger():
                pause_reason = "paused_battery"
            elif cfg["pauseOnCall"]:
                if other_process_using_camera(own_pid):
                    pause_reason = "paused_call"
                else:
                    if now - self.last_audio_check >= 3.0:
                        self.audio_in_call = call_audio_active()
                        self.last_audio_check = now
                    if self.audio_in_call:
                        pause_reason = "paused_call"

            if pause_reason:
                self.release_camera()
                self.near_since = None
                self.missed_frames = 0
                self.alert_active = False
                self.emit_status(pause_reason)
                time.sleep(2.0)
                continue

            target_dev = select_camera(self.cameras, cfg["camera"])
            if not self.open_camera(target_dev):
                self.near_since = None
                self.emit_status("paused_call" if cfg["pauseOnCall"] else "camera_unavailable")
                time.sleep(2.5)
                continue

            # Grab twice when buffer may hold a stale frame from 500ms ago
            ok = False
            frame = None
            assert self.cap is not None
            self.cap.grab()
            ok, frame = self.cap.retrieve()
            if not ok or frame is None:
                self.release_camera()
                self.emit_status("camera_unavailable")
                time.sleep(2.0)
                continue

            h, w = frame.shape[:2]
            if w > 384:
                scale_f = 384.0 / w
                frame = cv2.resize(frame, (384, max(1, int(h * scale_f))), interpolation=cv2.INTER_AREA)
                h, w = frame.shape[:2]

            rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
            mp_img = mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb)

            assert self.hand_detector is not None
            assert self.face_detector is not None

            # Hand-first gating: skip Face + Pose models completely when no
            # hands are visible in the frame (95%+ of typing time), keeping
            # steady-state CPU usage near ~1-3% of one core.
            hand_res = self.hand_detector.detect(mp_img)
            hand_lms = hand_res.hand_landmarks if hand_res.hand_landmarks else None

            if not hand_lms:
                det = DetectionResult(near=False, zone="", face_visible=True, hands_visible=False)
            else:
                face_res = self.face_detector.detect(mp_img)
                face_lms = face_res.face_landmarks[0] if face_res.face_landmarks else None

                # Run PoseLandmarker only as fallback when FaceLandmarker misses
                # (steep side-profile angle while looking at secondary monitor).
                pose_lms = None
                if face_lms is None:
                    pose_res = self.ensure_pose_detector().detect(mp_img)
                    pose_lms = pose_res.pose_landmarks[0] if pose_res.pose_landmarks else None

                det = evaluate_landmarks(
                    face_lms,
                    hand_lms,
                    pose_lms,
                    aspect=w / max(1.0, float(h)),
                    track_mode=cfg["trackMode"],
                    sensitivity=cfg["sensitivity"],
                )

            preset = SENSITIVITY_PRESETS[cfg["sensitivity"]]
            dwell_target = preset["dwell"]

            if det.near:
                self.missed_frames = 0
                if self.near_since is None:
                    self.near_since = now
                elapsed = now - self.near_since
                if elapsed >= dwell_target and now >= self.cooldown_until:
                    self.alert_active = True
                    self.cooldown_until = now + cfg["cooldownSeconds"]
                    self.emit_status(
                        "alert",
                        hands_near=True,
                        zone=det.zone,
                        face_visible=det.face_visible,
                        alert=True,
                        force=True,
                    )
                else:
                    self.emit_status(
                        "watching",
                        hands_near=True,
                        zone=det.zone,
                        face_visible=det.face_visible,
                        force=(self.last_state != "watching"),
                    )
                time.sleep(0.25)
            else:
                self.missed_frames += 1
                if self.missed_frames >= 2:
                    was_alert = self.alert_active
                    self.near_since = None
                    self.alert_active = False
                    self.emit_status(
                        "watching",
                        hands_near=False,
                        zone="",
                        face_visible=det.face_visible,
                        force=(was_alert or self.last_state != "watching"),
                    )
                time.sleep(0.50)


def main() -> None:
    watcher = HandsOffWatcher()

    def _stop(_signum: int, _frame: Any) -> None:
        watcher.running = False

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    try:
        watcher.run()
    finally:
        watcher.close()


if __name__ == "__main__":
    main()
