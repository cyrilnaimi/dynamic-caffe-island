#!/usr/bin/env bash
# Regenerates the user-manual screenshots in docs/manual/img/.
#
# Privacy by construction: every capture uses `screencapture -l <windowID>`
# on the app's OWN windows only (island panel, Until window). Nothing else on
# screen — desktop, other apps, notifications, menu bar, cursor — can appear.
#
#   scripts/capture-manual.sh          # English + French
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${APP:-/Applications/Caffe Island.app}"
IMG="$ROOT/docs/manual/img"
mkdir -p "$IMG"

# Prints the window number of the app window matching layer and/or title.
win() { # $1 = layer or "", $2 = title or ""
  swift -e "import CoreGraphics
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in l where (w[\"kCGWindowOwnerName\"] as? String)?.contains(\"Caffe\") == true {
  let layer = w[\"kCGWindowLayer\"] as! Int, name = w[\"kCGWindowName\"] as? String ?? \"\"
  if (\"$1\".isEmpty || String(layer) == \"$1\") && (\"$2\".isEmpty || name == \"$2\") { print(w[\"kCGWindowNumber\"]!); break }
}" 2>/dev/null
}
island() { screencapture -x -o -l "$(win 27 "")" "$IMG/$1.png"; }
# -a: the links must reach the app under test, not another installed copy.
send() { open -g -a "$APP" "$1"; sleep "${2:-1.5}"; }

for lang in en fr; do
  case $lang in
    en) title="Keep Awake Until" ;;
    fr) title="Garder éveillé jusqu’à" ;;
  esac
  pkill -x "Caffe Island" 2>/dev/null || true; sleep 1
  open "$APP" --args -AppleLanguages "($lang)"; sleep 3

  island "$lang-idle"
  send "caffe://peek" 1.2;             island "$lang-expanded-idle"; sleep 5
  send "caffe://start?minutes=30" 0.7; island "$lang-toast"
  sleep 3;                             island "$lang-live"
  send "caffe://peek" 1.2;             island "$lang-expanded"; sleep 5
  send "caffe://stop" 0.7;             island "$lang-stopped"; sleep 3
  send "caffe://pick" 2
  screencapture -x -o -l "$(win "" "$title")" "$IMG/$lang-until-window.png"

  # Glances (feature 002). Turned on with launch arguments only, so the
  # user's own settings are untouched; "show when empty" keeps the GitHub
  # mark visible with an empty inbox.
  case $lang in
    en) settings_title="Caffe Island Settings" ;;
    fr) settings_title="Réglages de Caffe Island" ;;
  esac
  glances=(-glance.usage.enabled YES -glance.inbox.enabled YES -glance.inbox.confirmedUseOfGH YES -glance.inbox.showWhenEmpty YES)
  pkill -x "Caffe Island" 2>/dev/null || true; sleep 1
  open "$APP" --args -AppleLanguages "($lang)" "${glances[@]}" -settingsTab glances; sleep 14
  island "$lang-glances"
  send "caffe://peek" 1.5;             island "$lang-glances-expanded"; sleep 5
  send "caffe://settings/usage" 9
  screencapture -x -o -l "$(win "" "$settings_title")" "$IMG/$lang-settings-glances.png"
  pkill -x "Caffe Island" 2>/dev/null || true; sleep 1
  open "$APP" --args -AppleLanguages "($lang)" "${glances[@]}" -island.showKeepAwake NO; sleep 14
  island "$lang-glances-only"
done

sips -Z 256 "$ROOT/App/Assets.xcassets/AppIcon.appiconset/icon_1024.png" --out "$IMG/icon.png" >/dev/null

# Trim transparent margins (island panel canvas is larger than the shape).
python3 - "$IMG" <<'PY' || echo "(Pillow not installed — skipping trim)"
import sys, glob
from PIL import Image
for f in glob.glob(sys.argv[1] + "/*-*.png"):
    im = Image.open(f).convert("RGBA")
    box = im.getchannel("A").point(lambda a: 255 if a > 8 else 0).getbbox()
    if box:
        l, t, r, b = box
        im.crop((max(0, l - 12), t, min(im.width, r + 12), min(im.height, b + 16))).save(f, optimize=True)
PY
pkill -x "Caffe Island"; sleep 1
ls -1 "$IMG"
