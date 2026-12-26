#!/usr/bin/env python3
"""Validate the Omarchy plugin manifest, referenced files, and QML structure."""

from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REQUIRED = ["schemaVersion", "id", "name", "version", "kinds", "entryPoints"]
KIND_ENTRY = {
    "bar": "bar",
    "bar-widget": "barWidget",
    "menu": "menu",
    "overlay": "overlay",
    "panel": "panel",
    "service": "service",
}
SECTIONS = {"left", "centerBegin", "center", "centerEnd", "tray", "right"}


def fail(msg: str) -> None:
    print(f"validate_plugin: {msg}", file=sys.stderr)
    raise SystemExit(1)


def check_manifest() -> dict:
    path = ROOT / "manifest.json"
    if not path.is_file():
        fail("missing manifest.json")
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        fail(f"manifest.json is not valid JSON: {exc}")
    if manifest.get("schemaVersion") != 1:
        fail("schemaVersion must be the number 1")
    for field in REQUIRED:
        if field not in manifest:
            fail(f"missing required field '{field}'")
    plugin_id = str(manifest["id"])
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", plugin_id) or ".." in plugin_id:
        fail(f"invalid plugin id '{plugin_id}'")
    if plugin_id.startswith("omarchy."):
        fail("plugin id uses the reserved omarchy.* namespace")
    kinds = manifest["kinds"]
    if not isinstance(kinds, list) or not kinds:
        fail("kinds must be a non-empty array")
    entry = manifest["entryPoints"]
    if not isinstance(entry, dict):
        fail("entryPoints must be an object")
    for kind in kinds:
        key = KIND_ENTRY.get(kind)
        if key and key not in entry:
            fail(f"kind '{kind}' requires entryPoints.{key}")
    for key, value in entry.items():
        if not isinstance(value, str) or not value or value.startswith("/") or ".." in value:
            fail(f"unsafe entry point {key}={value!r}")
        if not (ROOT / value).is_file():
            fail(f"entry point file not found: {value}")
    bar = manifest.get("barWidget") or {}
    section = bar.get("defaultSection")
    if section is not None and section not in SECTIONS:
        fail("barWidget.defaultSection is invalid")
    for dirpath, dirnames, filenames in os.walk(ROOT):
        if ".git" in dirnames:
            dirnames.remove(".git")
        for name in filenames + dirnames:
            p = Path(dirpath) / name
            if p.is_symlink():
                fail(f"symlinks are not allowed: {p.relative_to(ROOT)}")
    return manifest


def qml_files() -> list[Path]:
    return sorted(p for p in ROOT.rglob("*.qml") if ".git" not in p.parts)


def check_qml_syntax(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if text.count("{") != text.count("}"):
        fail(f"{path.relative_to(ROOT)}: unbalanced braces")
    if text.count("(") != text.count(")"):
        fail(f"{path.relative_to(ROOT)}: unbalanced parentheses")
    if "import QtQuick" not in text:
        fail(f"{path.relative_to(ROOT)}: missing import QtQuick")
    # Referenced local QML / JS
    for match in re.finditer(r'["\']([^"\']+\.(?:qml|js))["\']', text):
        rel = match.group(1)
        if rel.startswith("qs.") or rel.startswith("Qt"):
            continue
        candidate = (path.parent / rel).resolve()
        if not candidate.is_file():
            fail(f"{path.relative_to(ROOT)} references missing file {rel}")
    if "g95nc-ctl" in text and "bin/g95nc-ctl" not in text and "pluginDir" not in text:
        fail(f"{path.relative_to(ROOT)} mentions g95nc-ctl without a pluginDir path")
    rel = str(path.relative_to(ROOT))
    if "closeRequested" in text and rel.endswith("PopupBody.qml"):
        fail("ui/PopupBody.qml still declares the unused closeRequested signal")
    if "Qt.darker" in text:
        fail(f"{rel}: low-contrast Qt.darker caption text is not allowed")
    if "opacity: 0.4" in text or "opacity: 0.55" in text:
        if rel.endswith("PopupBody.qml"):
            fail(f"{rel}: faded opacity on popover controls is not allowed")
    if rel.endswith("Panel.qml") and "Flickable" not in text:
        fail("Panel.qml must wrap the popover body in a Flickable")
    if rel.endswith("PopupBody.qml"):
        for needle in ("hasCursor", "PanelSlider", "writeError", "2-way (last used)", "PIP WINDOW", "ensureCursorVisible", "clampCursor", "colorApplicable", "colorControlsEnabled", "Color  ·  n/a", "colorHintVisible", "last set", "paneSourcesEstimated", "Applying…", "ListModel"):
            if needle not in text:
                fail(f"ui/PopupBody.qml missing {needle}")
        if "Number(root.lighting.color || 0)" in text:
            fail("ui/PopupBody.qml still binds the color slider through lighting.color || 0")
        if "controlsEnabled: !!(service && !service.busy)" in text:
            fail("ui/PopupBody.qml still gates controls on service.busy")
        if "controlsEnabled: !!(service && !service.mutating)" in text or "!service.mutating" in text:
            fail("ui/PopupBody.qml must keep interactive controls clickable while a write is in flight")
        if re.search(r"onHovered\s*:", text) and "pointCursor" in text:
            fail("ui/PopupBody.qml onHovered must not stick the keyboard cursor")
        if "pointCursor" in text:
            fail("ui/PopupBody.qml must not move the keyboard cursor from mouse hover")
        if re.search(r"visible:\s*!root\.(controlsEnabled|lightingWritable|colorControlsEnabled)", text):
            fail("ui/PopupBody.qml still draws disabled-state sibling outline overlays")
        if "opacity:" in text:
            fail("ui/PopupBody.qml must not fade disabled controls with opacity")
        if "visible: !root.colorControlsEnabled" in text and "colorHintVisible" not in text:
            fail("ui/PopupBody.qml color n/a hint must not depend on mutating/controlsEnabled")
        apply_bus = text.split("function applyBus", 1)[-1].split("function nudgeColor", 1)[0]
        if "n > 0" in apply_bus:
            fail("ui/PopupBody.qml applyBus must allow 0 or empty to restore auto-detect")
        if "VCP 0x" in text or "SAM / 0x747B" in text or "BUS n" in text or "`ddcutil" in text:
            fail("ui/PopupBody.qml still exposes hardware jargon in user-facing strings")
        if "v !== null && v !== undefined" not in text:
            fail("ui/PopupBody.qml sourceActive must ignore null pane sources")
        headers = text.split("PanelSectionHeader")
        if len(headers) < 2:
            fail("ui/PopupBody.qml is missing PanelSectionHeader")
        for block in headers[1:]:
            snippet = block.split("}", 1)[0]
            if "color: root.ink" not in snippet:
                fail("every PanelSectionHeader must set color: root.ink")
    if rel.endswith("Service.qml"):
        for needle in ("writeError", "onRunningChanged", "watchdog", "pendingAction", "lastTwoWay", "watchdogMs", "normalizeLighting", "colorApplicable", "mutating", "polling", "syncBusyFlags", "mutateAttempt", "mutateRetry", "pendingDomains", "coalesceMutation", "applyOptimistic", "mergeStatus", "popoverOpen", "setPopoverOpen", "lastGoodStatus"):
            if needle not in text:
                fail(f"Service.qml missing {needle}")
        if "root.refresh()" in text.split("function finishMutation", 1)[-1].split("Process {", 1)[0]:
            fail("Service.qml must merge targeted write results instead of forcing a full status refresh")
        set_layout = text.split("function setLayout", 1)[-1].split("function setPaneInput", 1)[0]
        if "lastTwoWay" in set_layout:
            fail("Service.qml must not set lastTwoWay before a layout write succeeds")
        apply_status = text.split("function applyStatus", 1)[-1].split("function hasGoodStatus", 1)[0]
        if "function hasGoodStatus" in text:
            apply_status = text.split("function applyStatus", 1)[-1].split("function normalizeLighting", 1)[0]
        if 'errCode === "busy"' not in apply_status and 'parsed.code === "busy"' not in apply_status:
            fail("Service.qml applyStatus must ignore transient busy polls")
        if "hasGoodStatus" not in text:
            fail("Service.qml must preserve the last good status on ok === false")
        apply_settings = text.split("function applySettings", 1)[-1].split("function persistBus", 1)[0]
        if 'busText === "0"' not in apply_settings and "nextBus" not in apply_settings:
            fail("Service.qml applySettings must allow bus 0 or empty to restore auto-detect")
        persist_bus = text.split("function persistBus", 1)[-1].split("function ctlArgs", 1)[0]
        if "n > 0" in persist_bus:
            fail("Service.qml persistBus must allow clearing the bus override with 0")
    if rel.endswith("Panel.qml"):
        for needle in ("onMoveRequested", "onActivateRequested", "Single", "setPopoverOpen"):
            if needle not in text:
                fail(f"Panel.qml missing {needle}")
        opened = text.split("onOpenedChanged", 1)[-1]
        if "diagnose()" in opened:
            fail("Panel.qml still runs diagnose() on popover open; one status refresh is enough")
        if opened.count("refresh()") != 1:
            fail("Panel.qml must refresh status once when the popover opens")


def check_referenced_commands() -> None:
    ctl = ROOT / "bin" / "g95nc-ctl"
    if not ctl.is_file():
        fail("bin/g95nc-ctl is missing")
    if not os.access(ctl, os.X_OK):
        fail("bin/g95nc-ctl is not executable")
    for qml in qml_files():
        text = qml.read_text(encoding="utf-8")
        if "bin/g95nc-ctl" in text or "/g95nc-ctl" in text:
            if not ctl.is_file():
                fail(f"{qml.name} references g95nc-ctl which is missing")


def main() -> int:
    check_manifest()
    files = qml_files()
    if not files:
        fail("no QML files found")
    for path in files:
        check_qml_syntax(path)
    check_referenced_commands()
    print(f"manifest and {len(files)} QML files look valid")
    return 0


if __name__ == "__main__":
    sys.exit(main())
