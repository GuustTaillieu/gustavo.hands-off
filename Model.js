.pragma library

var MAX_JSON_LEN = 32768
var MAX_CAMERAS = 12
var MAX_TEXT_LEN = 120

var VALID_STATES = {
  installing: true,
  starting: true,
  watching: true,
  alert: true,
  paused: true,
  paused_battery: true,
  paused_call: true,
  paused_locked: true,
  camera_unavailable: true,
  error: true
}

var VALID_ZONES = {
  "": true,
  mouth: true,
  nose: true,
  face: true
}

// Neutralize HTML/rich-text markup before passing any dynamic string to an
// Omarchy-owned component whose internal Text.textFormat cannot be set
// (e.g. shared tooltips or desktop notifications).
function neutralizeMarkup(value) {
  var s = String(value === undefined || value === null ? "" : value)
  if (s.length > MAX_TEXT_LEN) s = s.slice(0, MAX_TEXT_LEN)
  return s
    .replace(/[\x00-\x1f\x7f]/g, " ")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;")
    .trim()
}

// Clean plain-text display string for Text.PlainText sinks.
function cleanPlainText(value, maxLen) {
  var limit = maxLen > 0 ? maxLen : MAX_TEXT_LEN
  var s = String(value === undefined || value === null ? "" : value)
    .replace(/[\x00-\x1f\x7f]/g, " ")
    .trim()
  return s.length > limit ? s.slice(0, limit) : s
}

function defaultConfig() {
  return {
    enabled: true,
    pausedUntil: 0,
    sessionLocked: false,
    chargerOnly: true,
    pauseOnCall: true,
    trackMode: "all",
    sensitivity: "normal",
    camera: "auto",
    overlaySeconds: 4,
    cooldownSeconds: 12
  }
}

function sanitizeConfig(raw) {
  var cfg = defaultConfig()
  if (!raw || typeof raw !== "object") return cfg
  if (raw.enabled !== undefined) cfg.enabled = !!raw.enabled
  if (raw.pausedUntil !== undefined) {
    var pu = Number(raw.pausedUntil)
    cfg.pausedUntil = isFinite(pu) && pu > 0 ? pu : 0
  }
  if (raw.sessionLocked !== undefined) cfg.sessionLocked = !!raw.sessionLocked
  if (raw.chargerOnly !== undefined) cfg.chargerOnly = !!raw.chargerOnly
  if (raw.pauseOnCall !== undefined) cfg.pauseOnCall = !!raw.pauseOnCall
  if (raw.trackMode === "all" || raw.trackMode === "mouth") cfg.trackMode = raw.trackMode
  if (raw.sensitivity === "low" || raw.sensitivity === "normal" || raw.sensitivity === "high")
    cfg.sensitivity = raw.sensitivity
  if (typeof raw.camera === "string") {
    var cam = cleanPlainText(raw.camera, 64)
    if (cam === "auto" || /^\/dev\/video\d+$/.test(cam)) cfg.camera = cam
  }
  if (raw.overlaySeconds !== undefined) {
    var os = Math.round(Number(raw.overlaySeconds))
    if (isFinite(os)) cfg.overlaySeconds = Math.max(2, Math.min(15, os))
  }
  if (raw.cooldownSeconds !== undefined) {
    var cs = Math.round(Number(raw.cooldownSeconds))
    if (isFinite(cs)) cfg.cooldownSeconds = Math.max(5, Math.min(60, cs))
  }
  return cfg
}

function parseWatcherLine(line) {
  var s = String(line || "").trim()
  if (!s || s.length > MAX_JSON_LEN || s.charAt(0) !== "{") return null
  var data = null
  try {
    data = JSON.parse(s)
  } catch (e) {
    return null
  }
  if (!data || typeof data !== "object") return null

  var watchState = String(data.state || "starting")
  if (!VALID_STATES[watchState]) watchState = "error"

  var zone = String(data.zone || "")
  if (!VALID_ZONES[zone]) zone = ""

  var activeCam = cleanPlainText(data.activeCamera || "", 64)
  if (activeCam && !/^\/dev\/video\d+$/.test(activeCam)) activeCam = ""

  var cams = []
  if (Array.isArray(data.cameras)) {
    var n = Math.min(MAX_CAMERAS, data.cameras.length)
    for (var i = 0; i < n; i++) {
      var item = data.cameras[i]
      if (!item || typeof item !== "object") continue
      var dev = cleanPlainText(item.device || "", 64)
      if (!/^\/dev\/video\d+$/.test(dev)) continue
      cams.push({
        device: dev,
        name: cleanPlainText(item.name || dev, 48),
        builtin: !!item.builtin
      })
    }
  }

  return {
    event: data.event === "alert" ? "alert" : "status",
    watchState: watchState,
    handsNear: !!data.handsNear,
    zone: zone,
    faceVisible: !!data.faceVisible,
    activeCamera: activeCam,
    cameras: cams,
    error: cleanPlainText(data.error || "", MAX_TEXT_LEN)
  }
}

function parseSnapshot(raw) {
  var s = String(raw || "").trim()
  if (!s || s.length > MAX_JSON_LEN) return null
  var data = null
  try {
    data = JSON.parse(s)
  } catch (e) {
    return null
  }
  if (!data || typeof data !== "object") return null
  var watchState = String(data.watchState || "starting")
  if (!VALID_STATES[watchState]) watchState = "starting"
  var zone = String(data.zone || "")
  if (!VALID_ZONES[zone]) zone = ""

  var cams = []
  if (Array.isArray(data.cameras)) {
    var n = Math.min(MAX_CAMERAS, data.cameras.length)
    for (var i = 0; i < n; i++) {
      var item = data.cameras[i]
      if (!item || typeof item !== "object") continue
      var dev = cleanPlainText(item.device || "", 64)
      if (!/^\/dev\/video\d+$/.test(dev)) continue
      cams.push({
        device: dev,
        name: cleanPlainText(item.name || dev, 48),
        builtin: !!item.builtin
      })
    }
  }

  var activeCam = cleanPlainText(data.activeCamera || "", 64)
  if (activeCam && !/^\/dev\/video\d+$/.test(activeCam)) activeCam = ""

  return {
    watchState: watchState,
    handsNear: !!data.handsNear,
    zone: zone,
    faceVisible: !!data.faceVisible,
    overlayOpen: !!data.overlayOpen,
    todayCount: Math.max(0, Math.min(99999, Math.round(Number(data.todayCount) || 0))),
    streakStartMs: Math.max(0, Number(data.streakStartMs) || 0),
    activeCamera: activeCam,
    cameras: cams,
    error: cleanPlainText(data.error || "", MAX_TEXT_LEN),
    config: sanitizeConfig(data.config)
  }
}

function barGlyph(watchState, handsNear, overlayOpen) {
  if (overlayOpen || watchState === "alert" || handsNear) return "\u{F0E47}" // md-hand_back_right
  if (watchState === "installing") return "\u{F0450}" // md-refresh
  if (watchState === "paused_battery") return "\u{F06A6}" // md-power_plug_off
  if (watchState === "paused_call") return "\u{F0568}" // md-video_off
  if (watchState === "paused" || watchState === "paused_locked") return "\u{F03E4}" // md-pause
  if (watchState === "error" || watchState === "camera_unavailable") return "\u{F0028}" // md-alert_circle
  return "\u{F1831}" // md-hand_back_right_off
}

function isDimmed(watchState) {
  return watchState === "paused"
    || watchState === "paused_battery"
    || watchState === "paused_call"
    || watchState === "paused_locked"
    || watchState === "starting"
    || watchState === "installing"
}

function isUrgent(watchState, handsNear, overlayOpen) {
  return !!overlayOpen || watchState === "alert" || !!handsNear || watchState === "error"
}

function formatDurationMinutes(totalSeconds) {
  var secs = Math.max(0, Math.floor(Number(totalSeconds) || 0))
  var mins = Math.floor(secs / 60)
  if (mins < 60) return { hours: 0, minutes: mins }
  var hours = Math.floor(mins / 60)
  return { hours: hours, minutes: mins % 60 }
}

function todayKey(nowMs) {
  var d = new Date(nowMs || Date.now())
  var y = d.getFullYear()
  var m = String(d.getMonth() + 1)
  if (m.length < 2) m = "0" + m
  var day = String(d.getDate())
  if (day.length < 2) day = "0" + day
  return y + "-" + m + "-" + day
}

function activeCameraLabel(cameras, activeDevice, fallbackLabel) {
  if (!activeDevice) return cleanPlainText(fallbackLabel || "", 48)
  if (Array.isArray(cameras)) {
    for (var i = 0; i < cameras.length; i++) {
      if (cameras[i] && cameras[i].device === activeDevice) {
        return cleanPlainText(cameras[i].name || activeDevice, 48)
      }
    }
  }
  return cleanPlainText(activeDevice, 48)
}
