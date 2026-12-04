#!/usr/bin/env python3
"""Compute xovi qmldiff 64-bit DJB2 hashes (seed 5481) for reMarkable OS 3.29.1.0."""
import sys

def djb2_hash64(text: str) -> int:
    h = 5481
    for b in text.encode("utf-8"):
        h = (h * 33 + b) & 0xFFFFFFFFFFFFFFFF
    return h

if __name__ == "__main__":
    if len(sys.argv) == 1:
        # Self-verify against DEVICE_PROFILE.md known 3.29.1.0 hashes
        checks = {
            "/qml/device/view/documentview/PdfTextSelectionHandler.qml": 12259112214001761982,
            "selectionMenu": 10742505294233132260,
            "qrc:/ark/icons/open_book": 7424607448732512620,
            "qrc:/ark/icons/notebook_sparkles": 10806537930630303861,
        }
        for s, expected in checks.items():
            got = djb2_hash64(s)
            assert got == expected, f"Mismatch for {s}: got {got}, expected {expected}"
        print("Verified all 4 DEVICE_PROFILE.md hashes successfully!")
        for s in [
            "/qml/device/view/navigator/Sidebar.qml",
            "qrc:/ark/icons/calendar",
            "SidebarItem",
            "sidebarDivider",
            "Qt",
            "console",
            "id",
            "onClicked",
        ]:
            print(f"{s} -> {djb2_hash64(s)}")
    else:
        for arg in sys.argv[1:]:
            print(f"{arg} -> {djb2_hash64(arg)}")
