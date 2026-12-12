#!/usr/bin/env python3
"""Unit & UI-safety regression tests for gustavo.hands-off."""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from dataclasses import dataclass
from pathlib import Path

PLUGIN_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(PLUGIN_DIR))

import watcher  # noqa: E402


@dataclass
class FakeLandmark:
    x: float
    y: float
    z: float = 0.0
    visibility: float = 1.0


def make_face_landmarks(cx: float = 0.5, cy: float = 0.5, w: float = 0.22, h: float = 0.30):
    lms = [FakeLandmark(cx, cy) for _ in range(468)]
    # Outline box
    for idx in watcher.FACE_OUTLINE_INDICES:
        lms[idx] = FakeLandmark(cx, cy)
    lms[10] = FakeLandmark(cx, cy - h / 2)       # forehead
    lms[152] = FakeLandmark(cx, cy + h / 2)      # chin
    lms[234] = FakeLandmark(cx - w / 2, cy)      # left cheek
    lms[454] = FakeLandmark(cx + w / 2, cy)      # right cheek
    # Mouth slightly below center
    for idx in watcher.MOUTH_INDICES:
        lms[idx] = FakeLandmark(cx, cy + h * 0.22)
    # Nose at center
    for idx in watcher.NOSE_INDICES:
        lms[idx] = FakeLandmark(cx, cy)
    return lms


def make_hand_landmarks(fx: float, fy: float):
    return [FakeLandmark(fx, fy) for _ in range(21)]


class WatcherGeometryTests(unittest.TestCase):
    def test_hands_far_away_is_clean(self):
        face = make_face_landmarks(0.5, 0.45)
        hand = make_hand_landmarks(0.15, 0.85)
        res = watcher.evaluate_landmarks(face, [hand], None, aspect=4 / 3, track_mode="all", sensitivity="normal")
        self.assertFalse(res.near)
        self.assertEqual(res.zone, "")
        self.assertTrue(res.face_visible)
        self.assertTrue(res.hands_visible)

    def test_nail_biting_mouth_detection(self):
        face = make_face_landmarks(0.5, 0.45)
        # Mouth is at y = 0.45 + 0.30*0.22 = 0.516
        hand = make_hand_landmarks(0.50, 0.52)
        res = watcher.evaluate_landmarks(face, [hand], None, aspect=4 / 3, track_mode="mouth", sensitivity="normal")
        self.assertTrue(res.near)
        self.assertEqual(res.zone, "mouth")

    def test_nose_detection_in_all_mode_ignored_in_mouth_mode(self):
        face = make_face_landmarks(0.5, 0.45)
        # Nose is at (0.5, 0.45); place hand near upper nose bridge away from mouth
        hand = make_hand_landmarks(0.50, 0.42)
        res_all = watcher.evaluate_landmarks(face, [hand], None, aspect=4 / 3, track_mode="all", sensitivity="normal")
        self.assertTrue(res_all.near)
        self.assertIn(res_all.zone, ("nose", "face"))

        res_mouth = watcher.evaluate_landmarks(face, [hand], None, aspect=4 / 3, track_mode="mouth", sensitivity="low")
        self.assertFalse(res_mouth.near)

    def test_pose_fallback_side_profile(self):
        pose = [FakeLandmark(0.5, 0.5, visibility=0.1) for _ in range(33)]
        pose[watcher.POSE_NOSE] = FakeLandmark(0.55, 0.40, visibility=0.9)
        pose[watcher.POSE_MOUTH_LEFT] = FakeLandmark(0.53, 0.46, visibility=0.9)
        pose[watcher.POSE_MOUTH_RIGHT] = FakeLandmark(0.55, 0.46, visibility=0.9)
        pose[watcher.POSE_LEFT_EAR] = FakeLandmark(0.45, 0.40, visibility=0.8)
        pose[watcher.POSE_RIGHT_EAR] = FakeLandmark(0.48, 0.40, visibility=0.8)
        pose[watcher.POSE_LEFT_SHOULDER] = FakeLandmark(0.42, 0.72, visibility=0.9)
        pose[watcher.POSE_RIGHT_SHOULDER] = FakeLandmark(0.58, 0.72, visibility=0.9)
        # Hand fingertip right at mouth in side profile
        hand = make_hand_landmarks(0.54, 0.46)
        res = watcher.evaluate_landmarks(None, [hand], pose, aspect=4 / 3, track_mode="all", sensitivity="normal")
        self.assertTrue(res.near)
        self.assertEqual(res.zone, "mouth")


class ModelSafetyTests(unittest.TestCase):
    def _run_js(self, expr: str):
        model_js = (PLUGIN_DIR / "Model.js").read_text(encoding="utf-8")
        # Strip QML `.pragma library` directive for node evaluation
        js_body = model_js.replace(".pragma library", "")
        script = f"""
{js_body}
const result = ({expr});
console.log(JSON.stringify(result));
"""
        proc = subprocess.run(["node", "-e", script], capture_output=True, text=True, check=True)
        return json.loads(proc.stdout)

    def test_neutralize_markup_escapes_html_and_tracker_img(self):
        payload = '<img src="https://example.invalid/tracker"> & <b>bold</b>\n\x00'
        out = self._run_js(f"neutralizeMarkup({json.dumps(payload)})")
        self.assertNotIn("<img", out)
        self.assertNotIn("<", out)
        self.assertNotIn(">", out)
        self.assertIn("&lt;img", out)
        self.assertNotIn("\x00", out)

    def test_parse_watcher_line_bounds_and_validates(self):
        bad_line = json.dumps({
            "event": "alert",
            "state": "injected_state",
            "zone": "<script>",
            "handsNear": True,
            "activeCamera": "; rm -rf /",
            "cameras": [
                {"device": "/dev/video0", "name": "<b>Cam</b>", "builtin": True},
                {"device": "../../etc/passwd", "name": "evil", "builtin": False},
            ],
            "error": "x" * 500,
        })
        parsed = self._run_js(f"parseWatcherLine({json.dumps(bad_line)})")
        self.assertEqual(parsed["watchState"], "error")
        self.assertEqual(parsed["zone"], "")
        self.assertEqual(parsed["activeCamera"], "")
        self.assertEqual(len(parsed["cameras"]), 1)
        self.assertEqual(parsed["cameras"][0]["device"], "/dev/video0")
        self.assertLessEqual(len(parsed["error"]), 120)

    def test_sanitize_config_clamps_values(self):
        raw = {
            "enabled": True,
            "trackMode": "evil",
            "sensitivity": "extreme",
            "camera": "/etc/passwd",
            "overlaySeconds": 999,
            "cooldownSeconds": -5,
        }
        cfg = self._run_js(f"sanitizeConfig({json.dumps(raw)})")
        self.assertEqual(cfg["trackMode"], "all")
        self.assertEqual(cfg["sensitivity"], "normal")
        self.assertEqual(cfg["camera"], "auto")
        self.assertEqual(cfg["overlaySeconds"], 15)
        self.assertEqual(cfg["cooldownSeconds"], 5)


if __name__ == "__main__":
    unittest.main()
