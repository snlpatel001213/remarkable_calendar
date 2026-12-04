#!/usr/bin/env bash
set -euo pipefail

HOST="${1:-root@10.11.99.1}"

echo "==> Removing rmCalendar QMD patch & QML app (keeping your /home/root/calendar/*.md notes safe)..."
ssh "$HOST" "rm -f /home/root/xovi/exthome/qt-resource-rebuilder/rmCalendar.qmd && rm -rf /home/root/.config/rmCalendar && systemctl restart xochitl"
echo "==> Done! Your notes in /home/root/calendar/ were preserved."
