#!/usr/bin/env bash
set -euo pipefail

HOST="${1:-root@10.11.99.1}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "==> Installing rmCalendar to $HOST ..."

# 1. Ensure device directories exist (Markdown data + SVG ink + QML app dir)
ssh "$HOST" "mkdir -p /home/root/.config/rmCalendar /home/root/calendar/ink /home/root/xovi/exthome/qt-resource-rebuilder"

# 2. Deploy QML + JS app files and xovi QMD patch
scp "$SCRIPT_DIR/src/CalendarStore.js" \
    "$SCRIPT_DIR/src/InkCanvas.qml" \
    "$SCRIPT_DIR/src/CalendarApp.qml" \
    "$HOST:/home/root/.config/rmCalendar/"

scp "$SCRIPT_DIR/src/rmCalendar.qmd" \
    "$HOST:/home/root/xovi/exthome/qt-resource-rebuilder/rmCalendar.qmd"

# 3. Seed a clean starter 2026.md ONLY if none exists yet (never overwrite user notes!)
ssh "$HOST" "if [ ! -f /home/root/calendar/2026.md ]; then cat << 'EOF' > /home/root/calendar/2026.md
# 2026

## Ranges
- 2026-01-05..2026-01-15 [blue] SFO Trip

## 2026-12-04
### Welcome to rmCalendar
- [x] Installed on reMarkable Paper Pro
- [ ] Tap **Mark** to highlight date spans in color
- [ ] Try the **✎ Ink** tab for handwritten pen notes
EOF
fi"

# 4. Restart xochitl (clean restart when xovi is active; falls back to xovi/start if needed)
echo "==> Restarting xochitl..."
ssh "$HOST" "if [ -d /etc/systemd/system/xochitl.service.d ]; then systemctl restart xochitl; else /home/root/xovi/start; fi"

echo "==> Done! Open the left sidebar on your reMarkable and tap Calendar."
