#!/usr/bin/env python3
"""Reproducible generator for Serena's curated ISC-licensed Lucide 1.89.0 starter symbol pack.

Downloads https://github.com/lucide-icons/lucide/archive/refs/tags/1.89.0.tar.gz into a temporary
directory (or reads an existing tarball via --tarball), copies the verbatim LICENSE into
docs/licenses/LUCIDE-LICENSE.txt, verifies SVG element compatibility with SerenaImage.SVGRasterizer,
and generates compact, budget-compliant Swift 6.4+ lookup tables under Sources/SerenaUI/.
"""

from __future__ import annotations

import argparse
import re
import sys
import tarfile
import tempfile
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Dict, List, Tuple

LUCIDE_VERSION = "1.89.0"
LUCIDE_PREFIX = f"lucide-{LUCIDE_VERSION}"
LUCIDE_TARBALL_URL = (
    f"https://github.com/lucide-icons/lucide/archive/refs/tags/{LUCIDE_VERSION}.tar.gz"
)
SUPPORTED_TAGS = {"path", "circle", "rect", "ellipse", "line", "polyline", "polygon", "g"}

# Curated 290 stroke icons from Lucide 1.89.0 across all 11 UI categories.
CURATED_ICONS: List[str] = [
    # 1. Navigation & Arrows (47)
    "chevron-left", "chevron-right", "chevron-up", "chevron-down",
    "chevrons-up-down", "chevrons-left", "chevrons-right", "chevrons-up", "chevrons-down",
    "circle-chevron-left", "circle-chevron-right", "circle-chevron-up", "circle-chevron-down",
    "arrow-left", "arrow-right", "arrow-up", "arrow-down",
    "arrow-up-right", "arrow-down-left", "arrow-up-left", "arrow-down-right",
    "arrow-left-right", "arrow-up-down",
    "circle-arrow-left", "circle-arrow-right", "circle-arrow-up", "circle-arrow-down",
    "corner-down-left", "corner-down-right", "corner-up-left", "corner-up-right",
    "refresh-cw", "refresh-ccw", "rotate-ccw", "rotate-cw", "undo-2", "redo-2",
    "external-link", "house", "compass", "menu",
    "panel-left", "panel-right", "panel-bottom",
    "maximize-2", "minimize-2", "move",
    # 2. Actions & Editing (32)
    "plus", "minus", "x", "check", "check-check",
    "copy", "clipboard", "clipboard-check", "scissors",
    "pencil", "square-pen", "trash", "archive",
    "download", "upload", "share", "share-2", "save",
    "funnel", "sliders-horizontal", "sliders-vertical", "search", "zoom-in", "zoom-out",
    "pin", "pin-off", "bookmark", "flag", "tag", "link", "link-broken", "paperclip",
    # 3. Files, Code, & Git (36)
    "file", "file-text", "file-code", "file-plus", "file-minus", "file-check", "file-x",
    "folder", "folder-open", "folder-plus", "folder-minus", "book-open",
    "git-branch", "git-commit-horizontal", "git-merge", "git-pull-request", "git-compare",
    "terminal", "code", "code-xml", "braces", "bug", "workflow",
    "cpu", "database", "server", "globe", "network", "wifi", "wifi-off",
    "cloud", "cloud-off", "cloud-upload", "cloud-download", "hard-drive", "package",
    # 4. Status, Alerts, & Security (29)
    "info", "circle-exclamation-point", "triangle-exclamation-point",
    "circle-check", "circle-x", "circle-question-mark", "circle-plus", "circle-minus",
    "shield", "shield-check", "shield-exclamation-point", "shield-off",
    "lock", "lock-open", "key", "fingerprint-pattern", "scan-face",
    "eye", "eye-off", "bell", "bell-off", "bell-ring",
    "flame", "zap", "zap-off", "sparkles", "wand-sparkles", "lightbulb", "circle-slash",
    # 5. Media & Playback (27)
    "play", "pause", "square", "circle-play", "circle-pause", "circle-stop",
    "skip-back", "skip-forward", "rewind", "fast-forward", "repeat", "shuffle",
    "volume-2", "volume-1", "volume-x", "mic", "mic-off",
    "video", "video-off", "camera", "camera-off", "image",
    "eighth-notes", "film", "headphones", "airplay", "rss",
    # 6. Layout, Views, & Typography (25)
    "list", "list-ordered", "list-checks", "list-tree", "list-filter",
    "layout-grid", "columns-2", "rows-2", "table", "kanban", "layers",
    "text-align-start", "text-align-center", "text-align-end", "text-align-justify",
    "letter-b", "italic", "underline", "strikethrough", "letter-h",
    "quote", "type", "hash", "at-sign", "languages",
    # 7. Users, Communication, & Social (21)
    "user", "users", "user-plus", "user-minus", "user-check", "circle-user",
    "mail", "mail-open", "inbox", "send",
    "message-square", "message-circle", "phone", "phone-off",
    "heart", "star", "thumbs-up", "thumbs-down", "award",
    "face-slightly-smiling", "face-slightly-frowning",
    # 8. Time, Calendar, & Weather (17)
    "clock", "timer", "calendar", "calendar-days", "rotate-ccw-clock", "alarm-clock",
    "map-pin", "map", "navigation",
    "sun", "moon", "sunrise", "cloud-sun", "cloud-rain", "snowflake", "wind", "thermometer",
    # 9. Charts, Data, & Commerce (16)
    "chart-bar", "chart-column", "chart-line", "chart-pie",
    "trending-up", "trending-down", "activity", "gauge",
    "credit-card", "shopping-cart", "receipt", "wallet",
    "percent", "dollar-sign", "briefcase", "rocket",
    # 10. Settings, Tools, & Hardware (24)
    "settings", "wrench", "hammer", "palette", "paintbrush", "pipette",
    "printer", "monitor", "laptop", "smartphone", "tablet",
    "keyboard", "mouse", "battery", "battery-low", "battery-medium", "battery-full",
    "battery-charging", "bluetooth", "usb", "qr-code", "power", "log-out", "log-in",
    # 11. Window & Keyboard Chrome (16)
    "ellipsis", "ellipsis-vertical", "grip-vertical", "grip-horizontal",
    "command", "option", "delete", "circle-dot",
    "square-check", "square-plus", "square-minus", "square-x",
    "circle", "square-dashed", "app-window", "panels-top-left",
]


def extract_inner_svg(raw: str, name: str) -> str:
    """Validate an SVG document and return a compact inner element fragment."""
    root = ET.fromstring(raw)
    vb = root.attrib.get("viewBox")
    if vb != "0 0 24 24":
        raise ValueError(f"Icon {name!r} has unexpected viewBox {vb!r}")
    for el in root.iter():
        tag = el.tag.split("}")[-1]
        if tag == "svg":
            continue
        if tag not in SUPPORTED_TAGS:
            raise ValueError(f"Icon {name!r} uses unsupported SVG tag <{tag}>")

    open_end = raw.index(">") + 1
    close_start = raw.rindex("</svg>")
    inner = raw[open_end:close_start].strip()
    compact = "".join(line.strip() for line in inner.splitlines())
    compact = re.sub(r"\s*/>", "/>", compact)
    compact = re.sub(r">\s+<", "><", compact)
    return compact


def build_filled_variants(stroke_bodies: Dict[str, str]) -> List[Tuple[str, str, bool]]:
    """Build 35 explicit filled and palette-ready emblem variants derived from Lucide geometry.

    Badge emblems use opacity="0.35" on their solid backdrop shape so SVGRasterizer promotes it
    to full-opacity secondaryColor under .palette / .hierarchical while preserving crisp contrast
    under .monochrome.
    """
    def first_path(icon: str) -> str:
        m = re.search(r'<path d="([^"]+)"', stroke_bodies[icon])
        if not m:
            raise ValueError(f"No <path d=...> in {icon}")
        return m.group(1)

    def all_paths(icon: str) -> List[str]:
        return re.findall(r'<path d="([^"]+)"', stroke_bodies[icon])

    bell_paths = all_paths("bell")
    pin_paths = all_paths("pin")
    file_paths = all_paths("file")
    house_paths = all_paths("house")
    settings_d = first_path("settings")
    eye_d = first_path("eye")
    tag_d = first_path("tag")
    flag_d = first_path("flag")
    tri_d = first_path("triangle-exclamation-point")
    trash_paths = all_paths("trash")

    variants: List[Tuple[str, str, bool]] = [
        # Solid single-shape filled icons (isFilled = True)
        ("star.fill", stroke_bodies["star"], True),
        ("heart.fill", stroke_bodies["heart"], True),
        ("bookmark.fill", stroke_bodies["bookmark"], True),
        ("folder.fill", stroke_bodies["folder"], True),
        ("play.fill", stroke_bodies["play"], True),
        ("circle.fill", stroke_bodies["circle"], True),
        ("square.fill", stroke_bodies["square"], True),
        ("bolt.fill", stroke_bodies["zap"], True),
        ("flame.fill", stroke_bodies["flame"], True),
        ("shield.fill", stroke_bodies["shield"], True),
        ("cloud.fill", stroke_bodies["cloud"], True),
        ("square.grid.2x2.fill", stroke_bodies["layout-grid"], True),
        ("bubble.left.fill", stroke_bodies["message-circle"], True),
        ("message.fill", stroke_bodies["message-square"], True),
        ("spark.fill", f'<path d="{first_path("sparkles")}"/>', True),
        # Compound & badge-emblem filled variants (isFilled = False; primary stroke + secondary fill)
        (
            "checkmark.circle.fill",
            '<circle cx="12" cy="12" r="10" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<path d="m16 9-5.5 5.5L8 12"/>',
            False,
        ),
        (
            "xmark.circle.fill",
            '<circle cx="12" cy="12" r="10" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<path d="m15 9-6 6"/><path d="m9 9 6 6"/>',
            False,
        ),
        (
            "exclamationmark.triangle.fill",
            f'<path d="{tri_d}" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<path d="M12 9v4"/><path d="M12 17h.01"/>',
            False,
        ),
        (
            "info.circle.fill",
            '<circle cx="12" cy="12" r="10" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<path d="M12 16v-4"/><path d="M12 8h.01"/>',
            False,
        ),
        (
            "plus.circle.fill",
            '<circle cx="12" cy="12" r="10" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<path d="M8 12h8"/><path d="M12 8v8"/>',
            False,
        ),
        (
            "minus.circle.fill",
            '<circle cx="12" cy="12" r="10" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<path d="M8 12h8"/>',
            False,
        ),
        (
            "exclamationmark.circle.fill",
            '<circle cx="12" cy="12" r="10" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<line x1="12" x2="12" y1="8" y2="12"/><line x1="12" x2="12.01" y1="16" y2="16"/>',
            False,
        ),
        (
            "questionmark.circle.fill",
            '<circle cx="12" cy="12" r="10" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<path d="M9 9.5a3 2.5 0 0 1 6 0c0 2-2 2-3 3.5"/><path d="M12 17h.01"/>',
            False,
        ),
        (
            "bell.fill",
            f'<path d="{bell_paths[1]}" fill="currentColor" stroke="none"/>'
            f'<path d="{bell_paths[0]}" fill="none" stroke="currentColor" data-layer="secondary"/>',
            False,
        ),
        (
            "lock.fill",
            '<rect width="18" height="11" x="3" y="11" rx="2" ry="2" fill="currentColor"'
            ' stroke="none"/>'
            '<path d="M7 11V7a5 5 0 0 1 10 0v4" fill="none" stroke="currentColor"'
            ' data-layer="secondary"/>',
            False,
        ),
        (
            "pin.fill",
            f'<path d="{pin_paths[1]}" fill="currentColor" stroke="none"/>'
            f'<path d="{pin_paths[0]}" fill="none" stroke="currentColor" data-layer="secondary"/>',
            False,
        ),
        (
            "trash.fill",
            f'<path d="{trash_paths[2]}" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<path d="M3 6h18"/><path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/>'
            '<path d="M10 11v6"/><path d="M14 11v6"/>',
            False,
        ),
        (
            "doc.fill",
            f'<path d="{file_paths[0]}" fill="currentColor" stroke="none" opacity="0.35"/>'
            f'<path d="{file_paths[1]}"/>',
            False,
        ),
        (
            "person.fill",
            '<circle cx="12" cy="7" r="4" fill="currentColor" stroke="none"/>'
            '<path d="M5 21v-2a4 4 0 0 1 4-4h6a4 4 0 0 1 4 4v2Z" fill="currentColor"'
            ' stroke="none" data-layer="secondary"/>',
            True,
        ),
        (
            "gearshape.fill",
            f'<path d="{settings_d}" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<circle cx="12" cy="12" r="3"/>',
            False,
        ),
        (
            "house.fill",
            f'<path d="{house_paths[1]}" fill="currentColor" stroke="none" opacity="0.35"/>'
            f'<path d="{house_paths[0]}"/>',
            False,
        ),
        (
            "eye.fill",
            f'<path d="{eye_d}" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<circle cx="12" cy="12" r="3" fill="currentColor" stroke="none"/>',
            False,
        ),
        (
            "tag.fill",
            f'<path d="{tag_d}" fill="currentColor" stroke="none" opacity="0.35"/>'
            '<circle cx="7.5" cy="7.5" r="1.5" fill="currentColor" stroke="none"/>',
            False,
        ),
        (
            "flag.fill",
            f'<path d="{flag_d}" fill="currentColor" stroke="none"/>'
            '<path d="M4 22V4" fill="none" stroke="currentColor" data-layer="secondary"/>',
            False,
        ),
        (
            "envelope.fill",
            '<rect x="2" y="4" width="20" height="16" rx="2" fill="currentColor"'
            ' stroke="none" opacity="0.35"/>'
            '<path d="m22 7-8.991 5.727a2 2 0 0 1-2.009 0L2 7"/>',
            False,
        ),
    ]
    return variants


# Semantically faithful SF Symbol, BuiltInIcon, and classic Lucide aliases (>= 480 entries).
# Note: Never map `X.circle` / `X.square` / `X.slash` onto bare `X`; SymbolCatalog synthesizes
# missing enclosure/slash variants automatically when no hand-crafted enclosed/slashed icon exists.
ALIASES: Dict[str, str] = {
    # --- BuiltInIcon camelCase & short names ---
    "gitBranch": "git-branch",
    "chevronRight": "chevron-right",
    "chevronDown": "chevron-down",
    "chevronLeft": "chevron-left",
    "sidebarLeft": "panel-left",
    "close": "x",
    "warning": "triangle-exclamation-point",
    "spark": "sparkles",
    "gear": "settings",
    "person": "user",
    "grid": "layout-grid",
    # --- Classic / alternate Lucide icon names ---
    "trash-2": "trash",
    "filter": "funnel",
    "unlink": "link-broken",
    "unlink-2": "link-broken",
    "circle-alert": "circle-exclamation-point",
    "alert-circle": "circle-exclamation-point",
    "triangle-alert": "triangle-exclamation-point",
    "alert-triangle": "triangle-exclamation-point",
    "circle-help": "circle-question-mark",
    "help-circle": "circle-question-mark",
    "shield-alert": "shield-exclamation-point",
    "music": "eighth-notes",
    "align-left": "text-align-start",
    "align-center": "text-align-center",
    "align-right": "text-align-end",
    "align-justify": "text-align-justify",
    "bold": "letter-b",
    "heading": "letter-h",
    "smile": "face-slightly-smiling",
    "frown": "face-slightly-frowning",
    "history": "rotate-ccw-clock",
    "home": "house",
    "sidebar": "panel-left",
    "more-horizontal": "ellipsis",
    "more-vertical": "ellipsis-vertical",
    "x-circle": "circle-x",
    "check-circle": "circle-check",
    "check-circle-2": "circle-check",
    "plus-circle": "circle-plus",
    "minus-circle": "circle-minus",
    "arrow-left-circle": "circle-arrow-left",
    "arrow-right-circle": "circle-arrow-right",
    "arrow-up-circle": "circle-arrow-up",
    "arrow-down-circle": "circle-arrow-down",
    "chevron-left-circle": "circle-chevron-left",
    "chevron-right-circle": "circle-chevron-right",
    "chevron-up-circle": "circle-chevron-up",
    "chevron-down-circle": "circle-chevron-down",
    "play-circle": "circle-play",
    "pause-circle": "circle-pause",
    "stop-circle": "circle-stop",
    "plus-square": "square-plus",
    "minus-square": "square-minus",
    "x-square": "square-x",
    "check-square": "square-check",
    "unlock": "lock-open",
    "edit": "square-pen",
    "edit-2": "pencil",
    "edit-3": "pencil",
    "bar-chart": "chart-bar",
    "bar-chart-2": "chart-column",
    "bar-chart-3": "chart-column",
    "line-chart": "chart-line",
    "pie-chart": "chart-pie",
    "git-commit": "git-commit-horizontal",
    "user-circle": "circle-user",
    "user-circle-2": "circle-user",
    "slash": "circle-slash",
    "ban": "circle-slash",
    "sliders": "sliders-horizontal",
    "columns": "columns-2",
    "rows": "rows-2",
    "maximize": "maximize-2",
    "minimize": "minimize-2",
    "undo": "undo-2",
    "redo": "redo-2",
    "wand": "wand-sparkles",
    "wand-2": "wand-sparkles",
    "layout": "panels-top-left",
    "window": "app-window",
    "code-2": "code-xml",
    "calendar-range": "calendar-days",
    "refresh": "refresh-cw",
    "volume": "volume-1",
    "volume-off": "volume-x",
    "mute": "volume-x",
    "copy-check": "clipboard-check",
    "file-edit": "square-pen",
    "folder-closed": "folder",
    "cog": "settings",
    "bell-dot": "bell-ring",
    "sun-medium": "sun",
    "moon-star": "moon",
    "creditcard": "credit-card",
    "shopping-bag": "shopping-cart",
    "cart": "shopping-cart",
    "chat": "message-circle",
    "comment": "message-square",
    "email": "mail",
    "envelope": "mail",
    "magnifying-glass": "search",
    "zoom": "search",
    "expand": "maximize-2",
    "collapse": "minimize-2",
    "logout": "log-out",
    "login": "log-in",
    "sign-out": "log-out",
    "sign-in": "log-in",
    "stopwatch": "timer",
    "alarm": "alarm-clock",
    "location": "navigation",
    "pin-drop": "map-pin",
    "dashboard": "gauge",
    "speedometer": "gauge",
    "pulse": "activity",
    "bolt": "zap",
    "lightning": "zap",
    "fire": "flame",
    "bug-report": "bug",
    "console": "terminal",
    "shell": "terminal",
    "hdd": "hard-drive",
    "disk": "hard-drive",
    "drive": "hard-drive",
    "box": "package",
    "cube": "package",
    "world": "globe",
    "earth": "globe",
    "photo": "image",
    "picture": "image",
    "movie": "film",
    "microphone": "mic",
    "microphone-off": "mic-off",
    "headset": "headphones",
    "brush": "paintbrush",
    "eyedropper": "pipette",
    "color-palette": "palette",
    "desktop": "monitor",
    "display": "monitor",
    "screen": "monitor",
    "mobile": "smartphone",
    "cellphone": "smartphone",
    "ipad": "tablet",
    "iphone": "smartphone",
    "backspace": "delete",
    "cmd": "command",
    "alt": "option",
    "drag-handle": "grip-vertical",
    "sort": "chevrons-up-down",
    "filter-list": "list-filter",
    "grid-view": "layout-grid",
    "board": "kanban",
    "stack": "layers",
    "spreadsheet": "table",
    "font": "type",
    "hashtag": "hash",
    "mention": "at-sign",
    "trophy": "award",
    "medal": "award",
    "like": "thumbs-up",
    "dislike": "thumbs-down",
    "fingerprint": "fingerprint-pattern",
    "face-id": "scan-face",
    "qrcode": "qr-code",
    "translate": "languages",
    "book": "book-open",
    "idea": "lightbulb",
    "launch": "rocket",
    "feed": "rss",
    # --- 1. SF Symbols: Navigation & Arrows ---
    "chevron.left": "chevron-left",
    "chevron.backward": "chevron-left",
    "chevron.right": "chevron-right",
    "chevron.forward": "chevron-right",
    "chevron.up": "chevron-up",
    "chevron.down": "chevron-down",
    "chevron.up.chevron.down": "chevrons-up-down",
    "chevron.left.2": "chevrons-left",
    "chevron.backward.2": "chevrons-left",
    "chevron.right.2": "chevrons-right",
    "chevron.forward.2": "chevrons-right",
    "chevron.up.2": "chevrons-up",
    "chevron.down.2": "chevrons-down",
    "chevron.left.circle": "circle-chevron-left",
    "chevron.backward.circle": "circle-chevron-left",
    "chevron.right.circle": "circle-chevron-right",
    "chevron.forward.circle": "circle-chevron-right",
    "chevron.up.circle": "circle-chevron-up",
    "chevron.down.circle": "circle-chevron-down",
    "arrow.left": "arrow-left",
    "arrow.backward": "arrow-left",
    "arrow.right": "arrow-right",
    "arrow.forward": "arrow-right",
    "arrow.up": "arrow-up",
    "arrow.down": "arrow-down",
    "arrow.up.right": "arrow-up-right",
    "arrow.up.forward": "arrow-up-right",
    "arrow.down.left": "arrow-down-left",
    "arrow.down.backward": "arrow-down-left",
    "arrow.up.left": "arrow-up-left",
    "arrow.up.backward": "arrow-up-left",
    "arrow.down.right": "arrow-down-right",
    "arrow.down.forward": "arrow-down-right",
    "arrow.left.arrow.right": "arrow-left-right",
    "arrow.up.arrow.down": "arrow-up-down",
    "arrow.left.circle": "circle-arrow-left",
    "arrow.backward.circle": "circle-arrow-left",
    "arrow.right.circle": "circle-arrow-right",
    "arrow.forward.circle": "circle-arrow-right",
    "arrow.up.circle": "circle-arrow-up",
    "arrow.down.circle": "circle-arrow-down",
    "arrow.turn.down.left": "corner-down-left",
    "return": "corner-down-left",
    "return.left": "corner-down-left",
    "arrow.turn.down.right": "corner-down-right",
    "return.right": "corner-down-right",
    "arrow.turn.up.left": "corner-up-left",
    "arrow.turn.up.right": "corner-up-right",
    "arrow.clockwise": "refresh-cw",
    "arrow.triangle.2.circlepath": "refresh-cw",
    "arrow.counterclockwise": "refresh-ccw",
    "arrow.ccw": "rotate-ccw",
    "arrow.cw": "rotate-cw",
    "rotate.left": "rotate-ccw",
    "rotate.right": "rotate-cw",
    "arrow.uturn.backward": "undo-2",
    "arrow.uturn.left": "undo-2",
    "arrow.uturn.forward": "redo-2",
    "arrow.uturn.right": "redo-2",
    "arrow.up.right.square": "external-link",
    "arrow.up.forward.square": "external-link",
    "arrow.up.forward.app": "external-link",
    "safari": "compass",
    "location.north": "compass",
    "line.3.horizontal": "menu",
    "line.horizontal.3": "menu",
    "sidebar.left": "panel-left",
    "sidebar.leading": "panel-left",
    "sidebar.squares.left": "panel-left",
    "sidebar.right": "panel-right",
    "sidebar.trailing": "panel-right",
    "sidebar.squares.right": "panel-right",
    "rectangle.bottomthird.inset.filled": "panel-bottom",
    "dock.rectangle": "panel-bottom",
    "arrow.up.left.and.arrow.down.right": "maximize-2",
    "rectangle.expand.vertical": "maximize-2",
    "arrow.down.right.and.arrow.up.left": "minimize-2",
    "rectangle.compress.vertical": "minimize-2",
    "arrow.up.and.down.and.arrow.left.and.right": "move",
    # --- 2. SF Symbols: Actions & Editing ---
    "xmark": "x",
    "multiply": "x",
    "checkmark": "check",
    "checkmark.2": "check-check",
    "text.badge.checkmark": "check-check",
    "doc.on.doc": "copy",
    "square.on.square": "copy",
    "doc.on.clipboard": "clipboard",
    "list.clipboard": "clipboard",
    "clipboard.check": "clipboard-check",
    "checklist.checked": "clipboard-check",
    "checklist": "list-checks",
    "square.and.pencil": "square-pen",
    "pencil.line": "pencil",
    "archivebox": "archive",
    "tray.and.arrow.down": "download",
    "arrow.down.to.line": "download",
    "square.and.arrow.down": "download",
    "square.and.arrow.down.on.square": "download",
    "desktopcomputer.and.arrow.down": "download",
    "tray.and.arrow.up": "upload",
    "arrow.up.to.line": "upload",
    "square.and.arrow.up": "share",
    "square.and.arrow.up.on.square": "share-2",
    "point.3.connected.trianglepath.dotted": "share-2",
    "opticaldiscdrive": "save",
    "arrow.down.doc": "save",
    "line.3.horizontal.decrease": "funnel",
    "slider.horizontal.3": "sliders-horizontal",
    "slider.vertical.3": "sliders-vertical",
    "magnifyingglass": "search",
    "plus.magnifyingglass": "zoom-in",
    "arrow.up.left.and.down.right.magnifyingglass": "zoom-in",
    "minus.magnifyingglass": "zoom-out",
    "arrow.down.right.and.up.left.magnifyingglass": "zoom-out",
    "pin.slash": "pin-off",
    "mappin": "map-pin",
    "link.badge.plus": "link",
    "link.slash": "link-broken",
    # --- 3. SF Symbols: Files, Code, & Git ---
    "doc": "file",
    "doc.text": "file-text",
    "doc.plaintext": "file-text",
    "doc.richtext": "file-text",
    "doc.badge.ellipsis": "file-text",
    "doc.badge.gearshape": "file-code",
    "doc.text.below.ecg": "file-code",
    "doc.badge.plus": "file-plus",
    "doc.append": "file-plus",
    "doc.badge.minus": "file-minus",
    "doc.badge.checkmark": "file-check",
    "doc.badge.xmark": "file-x",
    "folder.badge.plus": "folder-plus",
    "folder.badge.minus": "folder-minus",
    "folder.open": "folder-open",
    "book.closed": "book-open",
    "books.vertical": "book-open",
    "arrow.triangle.branch": "git-branch",
    "tuningfork": "git-branch",
    "point.topleft.down.to.point.bottomright.curvepath": "git-commit-horizontal",
    "circle.and.line.horizontal": "git-commit-horizontal",
    "arrow.triangle.merge": "git-merge",
    "arrow.triangle.pull": "git-pull-request",
    "arrow.triangle.swap": "git-compare",
    "apple.terminal": "terminal",
    "chevron.left.forwardslash.chevron.right": "code-xml",
    "chevron.left.slash.chevron.right": "code",
    "curlybraces": "braces",
    "ladybug": "bug",
    "ant": "bug",
    "flowchart": "workflow",
    "memorychip": "cpu",
    "cylinder": "database",
    "cylinder.split.1x2": "database",
    "server.rack": "server",
    "globe.americas": "globe",
    "globe.europe.africa": "globe",
    "globe.asia.australia": "globe",
    "point.3.filled.connected.trianglepath.dotted": "network",
    "wifi.slash": "wifi-off",
    "icloud": "cloud",
    "icloud.slash": "cloud-off",
    "cloud.slash": "cloud-off",
    "icloud.and.arrow.up": "cloud-upload",
    "icloud.and.arrow.down": "cloud-download",
    "externaldrive": "hard-drive",
    "internaldrive": "hard-drive",
    "shippingbox": "package",
    "cube.box": "package",
    # --- 4. SF Symbols: Status, Alerts, & Security ---
    "info.circle": "info",
    "exclamationmark.circle": "circle-exclamation-point",
    "exclamationmark.octagon": "circle-exclamation-point",
    "exclamationmark.triangle": "triangle-exclamation-point",
    "checkmark.circle": "circle-check",
    "checkmark.seal": "circle-check",
    "xmark.circle": "circle-x",
    "questionmark.circle": "circle-question-mark",
    "plus.circle": "circle-plus",
    "minus.circle": "circle-minus",
    "nosign": "circle-slash",
    "slash.circle": "circle-slash",
    "checkmark.shield": "shield-check",
    "exclamationmark.shield": "shield-exclamation-point",
    "shield.slash": "shield-off",
    "lock.open": "lock-open",
    "key.horizontal": "key",
    "touchid": "fingerprint-pattern",
    "faceid": "scan-face",
    "eye.slash": "eye-off",
    "bell.slash": "bell-off",
    "bell.badge": "bell-ring",
    "bell.and.waves.left.and.right": "bell-ring",
    "bolt.slash": "zap-off",
    "wand.and.stars": "wand-sparkles",
    "wand.and.sparkles": "wand-sparkles",
    "lightbulb.max": "lightbulb",
    # --- 5. SF Symbols: Media & Playback ---
    "stop": "square",
    "stop.fill": "square.fill",
    "play.circle": "circle-play",
    "pause.circle": "circle-pause",
    "stop.circle": "circle-stop",
    "backward.end": "skip-back",
    "forward.end": "skip-forward",
    "backward": "rewind",
    "forward": "fast-forward",
    "speaker.wave.3": "volume-2",
    "speaker.wave.2": "volume-2",
    "speaker.wave.1": "volume-1",
    "speaker": "volume-1",
    "speaker.slash": "volume-x",
    "mic.slash": "mic-off",
    "video.slash": "video-off",
    "camera.slash": "camera-off",
    "photo.on.rectangle": "image",
    "music.note": "eighth-notes",
    "music.note.list": "eighth-notes",
    "film.stack": "film",
    "airplayaudio": "airplay",
    "airplayvideo": "airplay",
    "dot.radiowaves.up.forward": "rss",
    # --- 6. SF Symbols: Layout, Views, & Typography ---
    "list.bullet": "list",
    "list.dash": "list",
    "list.number": "list-ordered",
    "list.bullet.indent": "list-tree",
    "square.grid.2x2": "layout-grid",
    "rectangle.grid.2x2": "layout-grid",
    "square.grid.3x3": "layout-grid",
    "rectangle.split.2x1": "columns-2",
    "rectangle.split.1x2": "rows-2",
    "tablecells": "table",
    "list.bullet.rectangle": "table",
    "rectangle.3.group": "kanban",
    "rectangle.split.3x1": "kanban",
    "square.3.layers.3d": "layers",
    "square.stack.3d.up": "layers",
    "square.stack": "layers",
    "rectangle.on.rectangle": "layers",
    "text.alignleft": "text-align-start",
    "text.aligncenter": "text-align-center",
    "text.alignright": "text-align-end",
    "text.justify": "text-align-justify",
    "textformat.size": "letter-h",
    "text.quote": "quote",
    "quote.opening": "quote",
    "textformat": "type",
    "textformat.abc": "type",
    "character": "type",
    "character.textbox": "type",
    "number": "hash",
    "at": "at-sign",
    "character.bubble": "languages",
    # --- 7. SF Symbols: Users, Communication, & Social ---
    "person.2": "users",
    "person.3": "users",
    "person.badge.plus": "user-plus",
    "person.fill.badge.plus": "user-plus",
    "person.badge.minus": "user-minus",
    "person.badge.checkmark": "user-check",
    "person.fill.checkmark": "user-check",
    "person.crop.circle": "circle-user",
    "person.circle": "circle-user",
    "envelope.open": "mail-open",
    "tray": "inbox",
    "tray.full": "inbox",
    "paperplane": "send",
    "bubble.left": "message-circle",
    "bubble.right": "message-circle",
    "bubble.left.and.bubble.right": "message-circle",
    "ellipsis.bubble": "message-circle",
    "message": "message-square",
    "text.bubble": "message-square",
    "phone.down": "phone-off",
    "phone.slash": "phone-off",
    "hand.thumbsup": "thumbs-up",
    "hand.thumbsdown": "thumbs-down",
    "rosette": "award",
    "face.smiling": "face-slightly-smiling",
    # --- 8. SF Symbols: Time, Calendar, & Weather ---
    "clock.arrow.circlepath": "rotate-ccw-clock",
    "clock.arrow.2.circlepath": "rotate-ccw-clock",
    "calendar.badge.clock": "calendar-days",
    "mappin.and.ellipse": "map-pin",
    "sun.max": "sun",
    "sun.min": "sun",
    "moon.stars": "moon",
    "cloud.sun": "cloud-sun",
    "cloud.rain": "cloud-rain",
    "thermometer.medium": "thermometer",
    "thermometer.sun": "thermometer",
    "thermometer.snowflake": "thermometer",
    # --- 9. SF Symbols: Charts, Data, & Commerce ---
    "chart.bar": "chart-bar",
    "chart.bar.doc.horizontal": "chart-bar",
    "chart.bar.xaxis": "chart-column",
    "chart.xyaxis.line": "chart-line",
    "chart.pie": "chart-pie",
    "chart.line.uptrend.xyaxis": "trending-up",
    "chart.line.downtrend.xyaxis": "trending-down",
    "waveform.path.ecg": "activity",
    "waveform": "activity",
    "gauge.medium": "gauge",
    "gauge.with.needle": "gauge",
    "wallet.pass": "wallet",
    "banknote": "wallet",
    "bag": "shopping-cart",
    "cart.badge.plus": "shopping-cart",
    "dollarsign": "dollar-sign",
    "percent.ar": "percent",
    "flame.rocket": "rocket",
    # --- 10. SF Symbols: Settings, Tools, & Hardware ---
    "gearshape": "settings",
    "gearshape.2": "settings",
    "wrench.and.screwdriver": "wrench",
    "wrench.adjustable": "wrench",
    "paintpalette": "palette",
    "paintbrush.pointed": "paintbrush",
    "eyedropper.halffull": "pipette",
    "eyedropper.full": "pipette",
    "printer.dotmatrix": "printer",
    "desktopcomputer": "monitor",
    "display.2": "monitor",
    "laptopcomputer": "laptop",
    "macbook": "laptop",
    "ipad.landscape": "tablet",
    "keyboard.badge.ellipsis": "keyboard",
    "computermouse": "mouse",
    "magicmouse": "mouse",
    "battery.0": "battery",
    "battery.25": "battery-low",
    "battery.50": "battery-medium",
    "battery.75": "battery-medium",
    "battery.100": "battery-full",
    "battery.100.bolt": "battery-charging",
    "bolt.batteryblock": "battery-charging",
    "antenna.radiowaves.left.and.right": "bluetooth",
    "wave.3.right": "bluetooth",
    "cable.connector": "usb",
    "qrcode.viewfinder": "qr-code",
    "power.dotted": "power",
    "rectangle.portrait.and.arrow.right": "log-out",
    "escape": "log-out",
    "rectangle.portrait.and.arrow.forward": "log-in",
    # --- 11. SF Symbols: Window & Keyboard Chrome ---
    "ellipsis.vertical": "ellipsis-vertical",
    "delete.left": "delete",
    "delete.backward": "delete",
    "record.circle": "circle-dot",
    "smallcircle.filled.circle": "circle-dot",
    "circle.inset.filled": "circle-dot",
    "smallcircle.circle": "circle-dot",
    "dot.circle.and.cursorarrow": "circle-dot",
    "checkmark.square": "square-check",
    "plus.square": "square-plus",
    "plus.app": "square-plus",
    "minus.square": "square-minus",
    "minus.app": "square-minus",
    "xmark.square": "square-x",
    "xmark.app": "square-x",
    "square.dashed": "square-dashed",
    "rectangle.dashed": "square-dashed",
    "square.dotted": "square-dashed",
    "circle.dotted": "circle",
    "macwindow": "app-window",
    "macwindow.badge.plus": "app-window",
    "uiwindow.split.2x1": "panels-top-left",
    # --- 12. Explicit Filled Variant Aliases ---
    "circle-check.fill": "checkmark.circle.fill",
    "check-circle.fill": "checkmark.circle.fill",
    "circle-x.fill": "xmark.circle.fill",
    "x-circle.fill": "xmark.circle.fill",
    "triangle-exclamation-point.fill": "exclamationmark.triangle.fill",
    "triangle-alert.fill": "exclamationmark.triangle.fill",
    "alert-triangle.fill": "exclamationmark.triangle.fill",
    "warning.fill": "exclamationmark.triangle.fill",
    "info.fill": "info.circle.fill",
    "circle-plus.fill": "plus.circle.fill",
    "plus-circle.fill": "plus.circle.fill",
    "circle-minus.fill": "minus.circle.fill",
    "minus-circle.fill": "minus.circle.fill",
    "circle-exclamation-point.fill": "exclamationmark.circle.fill",
    "circle-alert.fill": "exclamationmark.circle.fill",
    "alert-circle.fill": "exclamationmark.circle.fill",
    "circle-question-mark.fill": "questionmark.circle.fill",
    "circle-help.fill": "questionmark.circle.fill",
    "help-circle.fill": "questionmark.circle.fill",
    "file.fill": "doc.fill",
    "doc.text.fill": "doc.fill",
    "doc.plaintext.fill": "doc.fill",
    "user.fill": "person.fill",
    "gear.fill": "gearshape.fill",
    "settings.fill": "gearshape.fill",
    "home.fill": "house.fill",
    "zap.fill": "bolt.fill",
    "icloud.fill": "cloud.fill",
    "mail.fill": "envelope.fill",
    "rectangle.grid.2x2.fill": "square.grid.2x2.fill",
    "layout-grid.fill": "square.grid.2x2.fill",
    "sparkles.fill": "spark.fill",
    "message-circle.fill": "bubble.left.fill",
    "bubble.right.fill": "bubble.left.fill",
    "message-square.fill": "message.fill",
    "text.bubble.fill": "message.fill",
    "ellipsis.bubble.fill": "bubble.left.fill",
}


def validate_alias_semantics(aliases: Dict[str, str]) -> None:
    """Ensure .circle / .square / .slash aliases only target icons that genuinely have those shapes."""
    for alias, target in aliases.items():
        if alias.endswith(".circle"):
            ok = (
                "circle" in target
                or target in {"info"}
            )
            if not ok:
                raise ValueError(
                    f"Alias {alias!r} -> {target!r} drops .circle semantics; let SymbolCatalog synthesize it"
                )
        if alias.endswith(".slash"):
            ok = any(tok in target for tok in ("off", "broken", "slash", "volume-x"))
            if not ok:
                raise ValueError(
                    f"Alias {alias!r} -> {target!r} drops .slash semantics; let SymbolCatalog synthesize it"
                )
        if alias.endswith(".square"):
            ok = (
                "square" in target
                or target in {"external-link", "copy", "download", "share-2"}
            )
            if not ok:
                raise ValueError(
                    f"Alias {alias!r} -> {target!r} drops .square semantics; let SymbolCatalog synthesize it"
                )


def format_swift_string_expr(text: str, indent: str = "      ") -> List[str]:
    """Format a Swift string expression staying strictly <= 100 columns."""
    single = f'return #"{text}"#'
    if len(indent) + len(single) <= 98 and "#" not in text:
        return [f"{indent}{single}"]

    inner_indent = indent + "  "
    max_chunk = 98 - len(inner_indent) - 1
    chunks: List[str] = []
    pos = 0
    while pos < len(text):
        end = min(pos + max_chunk, len(text))
        if end < len(text):
            split_at = text.rfind("<", pos + max_chunk // 2, end)
            if split_at > pos:
                end = split_at
        chunks.append(text[pos:end])
        pos = end

    lines = [f'{indent}return """']
    for idx, chunk in enumerate(chunks):
        suffix = "\\" if idx < len(chunks) - 1 else ""
        lines.append(f"{inner_indent}{chunk}{suffix}")
    lines.append(f'{inner_indent}"""')
    return lines


def render_stroke_data_file(
    part_index: int,
    entries: List[Tuple[str, str]],
) -> str:
    """Render one StarterSymbolPack+DataNN.swift file (< 320 lines, functions < 70 lines)."""
    header = [
        f"// Generated by scripts/generate_starter_symbols.py from Lucide v{LUCIDE_VERSION} (ISC).",
        "// Do not edit by hand; re-run scripts/generate_starter_symbols.py to update.",
        "",
        "extension SerenaStarterSymbolPack {",
    ]

    chunks: List[List[Tuple[str, str]]] = []
    cur_chunk: List[Tuple[str, str]] = []
    cur_lines = 4
    for name, body in entries:
        expr_lines = format_swift_string_expr(body)
        cost = 1 + len(expr_lines)
        if cur_chunk and (cur_lines + cost > 64):
            chunks.append(cur_chunk)
            cur_chunk = []
            cur_lines = 4
        cur_chunk.append((name, body))
        cur_lines += cost
    if cur_chunk:
        chunks.append(cur_chunk)

    lines = list(header)
    names_list: List[str] = [n for n, _ in entries]
    lines.append(f"  internal static let strokeNamesPart{part_index:02d}: [String] = [")
    row = "    "
    for name in names_list:
        token = f'"{name}",'
        if len(row) + len(token) + 1 > 98:
            lines.append(row.rstrip())
            row = "    "
        row += token + " "
    if row.strip():
        lines.append(row.rstrip())
    lines.append("  ]")
    lines.append("")

    lines.append(
        f"  internal static func strokeBodyPart{part_index:02d}(for name: String) -> String? {{"
    )
    for idx in range(len(chunks)):
        lines.append(
            f"    if let hit = strokeBodyPart{part_index:02d}Chunk{idx + 1}(name) {{ return hit }}"
        )
    lines.append("    return nil")
    lines.append("  }")

    for idx, chunk in enumerate(chunks):
        lines.append("")
        lines.append(
            f"  private static func strokeBodyPart{part_index:02d}Chunk{idx + 1}(_ name: String)"
            " -> String? {"
        )
        lines.append("    switch name {")
        for name, body in chunk:
            lines.append(f'    case "{name}":')
            lines.extend(format_swift_string_expr(body))
        lines.append("    default:")
        lines.append("      return nil")
        lines.append("    }")
        lines.append("  }")

    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def render_filled_file(variants: List[Tuple[str, str, bool]]) -> str:
    """Render StarterSymbolPack+Filled.swift (< 320 lines, functions < 65 lines)."""
    lines = [
        f"// Generated by scripts/generate_starter_symbols.py from Lucide v{LUCIDE_VERSION} (ISC).",
        "// Do not edit by hand; re-run scripts/generate_starter_symbols.py to update.",
        "",
        "extension SerenaStarterSymbolPack {",
        "  internal static let filledVariantNames: [String] = [",
    ]
    row = "    "
    for name, _, _ in variants:
        token = f'"{name}",'
        if len(row) + len(token) + 1 > 98:
            lines.append(row.rstrip())
            row = "    "
        row += token + " "
    if row.strip():
        lines.append(row.rstrip())
    lines.append("  ]")
    lines.append("")

    chunks: List[List[Tuple[str, str, bool]]] = []
    cur_chunk: List[Tuple[str, str, bool]] = []
    cur_lines = 4
    for name, body, is_filled in variants:
        expr_lines = format_swift_string_expr(body, indent="      ")
        cost = 1 + len(expr_lines) + 2
        if cur_chunk and (cur_lines + cost > 62):
            chunks.append(cur_chunk)
            cur_chunk = []
            cur_lines = 4
        cur_chunk.append((name, body, is_filled))
        cur_lines += cost
    if cur_chunk:
        chunks.append(cur_chunk)

    lines.append("  internal static func filledSpec(for name: String) -> (String, Bool)? {")
    for idx in range(len(chunks)):
        lines.append(f"    if let hit = filledSpecChunk{idx + 1}(name) {{ return hit }}")
    lines.append("    return nil")
    lines.append("  }")

    for idx, chunk in enumerate(chunks):
        lines.append("")
        lines.append(
            f"  private static func filledSpecChunk{idx + 1}(_ name: String) -> (String, Bool)? {{"
        )
        lines.append("    switch name {")
        for name, body, is_filled in chunk:
            flag = "true" if is_filled else "false"
            lines.append(f'    case "{name}":')
            expr_lines = format_swift_string_expr(body, indent="      ")
            first = expr_lines[0].replace("return ", "let body = ", 1)
            lines.append(first)
            lines.extend(expr_lines[1:])
            lines.append(f"      return (body, {flag})")
        lines.append("    default:")
        lines.append("      return nil")
        lines.append("    }")
        lines.append("  }")

    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def render_alias_file(
    part_index: int,
    pairs: List[Tuple[str, str]],
) -> str:
    """Render one StarterSymbolPack+AliasesNN.swift file (< 320 lines, functions < 65 lines)."""
    lines = [
        f"// Generated by scripts/generate_starter_symbols.py from Lucide v{LUCIDE_VERSION} (ISC).",
        "// Do not edit by hand; re-run scripts/generate_starter_symbols.py to update.",
        "",
        "extension SerenaStarterSymbolPack {",
        f"  internal static let aliasNamesPart{part_index:02d}: [String] = [",
    ]
    row = "    "
    for alias, _ in pairs:
        token = f'"{alias}",'
        if len(row) + len(token) + 1 > 98:
            lines.append(row.rstrip())
            row = "    "
        row += token + " "
    if row.strip():
        lines.append(row.rstrip())
    lines.append("  ]")
    lines.append("")

    func_size = 50
    chunks = [pairs[i : i + func_size] for i in range(0, len(pairs), func_size)]

    lines.append(
        f"  internal static func aliasTargetPart{part_index:02d}(for name: String) -> String? {{"
    )
    for idx in range(len(chunks)):
        lines.append(
            f"    if let hit = aliasTargetPart{part_index:02d}Chunk{idx + 1}(name)"
            " { return hit }"
        )
    lines.append("    return nil")
    lines.append("  }")

    for idx, chunk in enumerate(chunks):
        lines.append("")
        lines.append(
            f"  private static func aliasTargetPart{part_index:02d}Chunk{idx + 1}(_ name: String)"
            " -> String? {"
        )
        lines.append("    switch name {")
        for alias, target in chunk:
            single = f'    case "{alias}": return "{target}"'
            if len(single) <= 98:
                lines.append(single)
            else:
                lines.append(f'    case "{alias}":')
                lines.append(f'      return "{target}"')
        lines.append("    default:")
        lines.append("      return nil")
        lines.append("    }")
        lines.append("  }")

    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def split_stroke_entries_into_files(
    entries: List[Tuple[str, str]],
    max_file_lines: int = 310,
) -> List[List[Tuple[str, str]]]:
    """Greedily partition sorted stroke entries so every generated file stays under 310 lines."""
    parts: List[List[Tuple[str, str]]] = []
    current: List[Tuple[str, str]] = []
    for entry in entries:
        trial = current + [entry]
        rendered = render_stroke_data_file(len(parts) + 1, trial)
        if current and rendered.count("\n") > max_file_lines:
            parts.append(current)
            current = [entry]
        else:
            current = trial
    if current:
        parts.append(current)
    return parts


def split_alias_pairs_into_files(
    pairs: List[Tuple[str, str]],
    max_file_lines: int = 310,
) -> List[List[Tuple[str, str]]]:
    """Greedily partition sorted alias pairs so every generated file stays under 310 lines."""
    parts: List[List[Tuple[str, str]]] = []
    current: List[Tuple[str, str]] = []
    for pair in pairs:
        trial = current + [pair]
        rendered = render_alias_file(len(parts) + 1, trial)
        if current and rendered.count("\n") > max_file_lines:
            parts.append(current)
            current = [pair]
        else:
            current = trial
    if current:
        parts.append(current)
    return parts


def render_dispatch_file(stroke_part_count: int, alias_part_count: int) -> str:
    """Render StarterSymbolPack+Dispatch.swift wiring all generated lookup partitions cleanly."""
    lines = [
        f"// Generated by scripts/generate_starter_symbols.py from Lucide v{LUCIDE_VERSION} (ISC).",
        "// Do not edit by hand; re-run scripts/generate_starter_symbols.py to update.",
        "",
        "extension SerenaStarterSymbolPack {",
        "  internal static func collectAllCanonicalNames() -> [String] {",
        "    var names: [String] = []",
    ]
    for i in range(1, stroke_part_count + 1):
        lines.append(f"    names.append(contentsOf: strokeNamesPart{i:02d})")
    lines.append("    names.append(contentsOf: filledVariantNames)")
    lines.append("    names.sort()")
    lines.append("    return names")
    lines.append("  }")
    lines.append("")
    lines.append("  internal static func collectAllAliasNames() -> [String] {")
    lines.append("    var names: [String] = []")
    for i in range(1, alias_part_count + 1):
        lines.append(f"    names.append(contentsOf: aliasNamesPart{i:02d})")
    lines.append("    names.sort()")
    lines.append("    return names")
    lines.append("  }")
    lines.append("")
    lines.append("  internal static func lookupStrokeBody(for name: String) -> String? {")
    for i in range(1, stroke_part_count + 1):
        lines.append(f"    if let hit = strokeBodyPart{i:02d}(for: name) {{ return hit }}")
    lines.append("    return nil")
    lines.append("  }")
    lines.append("")
    lines.append("  internal static func lookupAliasTarget(for name: String) -> String? {")
    for i in range(1, alias_part_count + 1):
        lines.append(f"    if let hit = aliasTargetPart{i:02d}(for: name) {{ return hit }}")
    lines.append("    return nil")
    lines.append("  }")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate Serena Lucide starter symbol pack.")
    parser.add_argument(
        "--tarball",
        type=Path,
        default=None,
        help="Optional local path to lucide-1.89.0.tar.gz for offline generation.",
    )
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=Path(__file__).resolve().parent.parent,
        help="Repository root directory.",
    )
    args = parser.parse_args()

    repo_root: Path = args.repo_root
    ui_dir = repo_root / "Sources" / "SerenaUI"
    license_dest = repo_root / "docs" / "licenses" / "LUCIDE-LICENSE.txt"

    temp_ctx = None
    tarball_path = args.tarball
    if tarball_path is None:
        temp_ctx = tempfile.TemporaryDirectory(prefix="serena-lucide-")
        tarball_path = Path(temp_ctx.name) / f"lucide-{LUCIDE_VERSION}.tar.gz"
        print(f"Downloading {LUCIDE_TARBALL_URL} ...")
        urllib.request.urlretrieve(LUCIDE_TARBALL_URL, tarball_path)

    try:
        with tarfile.open(tarball_path, "r:gz") as tf:
            license_member = tf.extractfile(f"{LUCIDE_PREFIX}/LICENSE")
            if license_member is None:
                raise FileNotFoundError(f"Missing {LUCIDE_PREFIX}/LICENSE in tarball")
            license_text = license_member.read().decode("utf-8")

            stroke_bodies: Dict[str, str] = {}
            for name in sorted(set(CURATED_ICONS)):
                svg_member = tf.extractfile(f"{LUCIDE_PREFIX}/icons/{name}.svg")
                if svg_member is None:
                    raise FileNotFoundError(f"Icon {name!r} missing in Lucide {LUCIDE_VERSION}")
                raw_svg = svg_member.read().decode("utf-8")
                stroke_bodies[name] = extract_inner_svg(raw_svg, name)
    finally:
        if temp_ctx is not None:
            temp_ctx.cleanup()

    filled_variants = sorted(build_filled_variants(stroke_bodies), key=lambda item: item[0])
    canonical_set = set(stroke_bodies.keys()) | {name for name, _, _ in filled_variants}

    cleaned_aliases: Dict[str, str] = {}
    for alias, target in ALIASES.items():
        if alias in canonical_set:
            continue
        if target not in canonical_set:
            raise ValueError(f"Alias {alias!r} points to unknown canonical symbol {target!r}")
        cleaned_aliases[alias] = target

    validate_alias_semantics(cleaned_aliases)

    license_dest.parent.mkdir(parents=True, exist_ok=True)
    license_dest.write_text(license_text, encoding="utf-8")

    for old in ui_dir.glob("StarterSymbolPack+Data*.swift"):
        old.unlink()
    for old in ui_dir.glob("StarterSymbolPack+Aliases*.swift"):
        old.unlink()

    stroke_entries = sorted(stroke_bodies.items())
    stroke_parts = split_stroke_entries_into_files(stroke_entries)
    alias_pairs = sorted(cleaned_aliases.items())
    alias_parts = split_alias_pairs_into_files(alias_pairs)

    written: List[Tuple[Path, int]] = []
    for idx, entries in enumerate(stroke_parts, start=1):
        out_path = ui_dir / f"StarterSymbolPack+Data{idx:02d}.swift"
        content = render_stroke_data_file(idx, entries)
        out_path.write_text(content, encoding="utf-8")
        written.append((out_path, content.count("\n")))

    filled_path = ui_dir / "StarterSymbolPack+Filled.swift"
    filled_content = render_filled_file(filled_variants)
    filled_path.write_text(filled_content, encoding="utf-8")
    written.append((filled_path, filled_content.count("\n")))

    for idx, pairs in enumerate(alias_parts, start=1):
        out_path = ui_dir / f"StarterSymbolPack+Aliases{idx:02d}.swift"
        content = render_alias_file(idx, pairs)
        out_path.write_text(content, encoding="utf-8")
        written.append((out_path, content.count("\n")))

    dispatch_path = ui_dir / "StarterSymbolPack+Dispatch.swift"
    dispatch_content = render_dispatch_file(len(stroke_parts), len(alias_parts))
    dispatch_path.write_text(dispatch_content, encoding="utf-8")
    written.append((dispatch_path, dispatch_content.count("\n")))

    stroke_bytes = sum(len(v.encode("utf-8")) for v in stroke_bodies.values())
    filled_bytes = sum(len(b.encode("utf-8")) for _, b, _ in filled_variants)
    total_svg_bytes = stroke_bytes + filled_bytes

    print(f"Lucide version:     {LUCIDE_VERSION}")
    print(f"Stroke icons:       {len(stroke_bodies)}")
    print(f"Filled variants:    {len(filled_variants)}")
    print(f"Total canonical:    {len(canonical_set)}")
    print(f"Aliases:            {len(cleaned_aliases)}")
    print(f"Compact SVG bytes:  {total_svg_bytes} ({total_svg_bytes / 1024:.2f} KB)")
    print(f"License written:    {license_dest.relative_to(repo_root)}")
    for path, line_count in written:
        print(f"Generated:          {path.relative_to(repo_root)} ({line_count} lines)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
