from __future__ import annotations

import json
import sys
import zipfile
from pathlib import Path

RUNTIME_FILES = (
    "manifest.json",
    "background.js",
    "content.js",
    "popup.html",
    "popup.css",
    "popup.js",
)

EXPECTED_GECKO_ID = "multipad@multipad.com"
DETERMINISTIC_DATE_TIME = (2026, 1, 1, 0, 0, 0)


def validate_extension_dir(ext_dir: Path) -> list[str]:
    if not ext_dir.is_dir():
        raise FileNotFoundError(f"Extension directory not found: {ext_dir}")

    manifest_path = ext_dir / "manifest.json"
    if not manifest_path.is_file():
        raise FileNotFoundError(f"Missing required file: {manifest_path}")

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if manifest.get("manifest_version") != 3:
        raise ValueError(f"Expected manifest_version 3, got {manifest.get('manifest_version')}")

    gecko_id = (
        manifest.get("browser_specific_settings", {})
        .get("gecko", {})
        .get("id")
    )
    if gecko_id != EXPECTED_GECKO_ID:
        raise ValueError(f"Expected gecko.id '{EXPECTED_GECKO_ID}', got '{gecko_id}'")

    # Collect required runtime files + manifest-declared icons
    entries = set(RUNTIME_FILES)

    for icon_map in (
        manifest.get("icons", {}),
        manifest.get("action", {}).get("default_icon", {}),
    ):
        if isinstance(icon_map, dict):
            for rel_icon in icon_map.values():
                if isinstance(rel_icon, str) and rel_icon:
                    entries.add(rel_icon)

    icons_dir = ext_dir / "icons"
    if icons_dir.is_dir():
        for icon_path in sorted(icons_dir.iterdir()):
            if icon_path.is_file() and icon_path.suffix.lower() == ".png":
                entries.add(f"icons/{icon_path.name}")

    # Enforce strict allowlist and verify every entry exists on disk
    clean_entries: list[str] = []
    for rel in sorted(entries):
        if rel.startswith("test/") or "/test/" in rel or rel.endswith((".xpi", ".zip", ".DS_Store")):
            raise ValueError(f"Disallowed archive entry: {rel}")
        src = ext_dir / rel
        if not src.is_file():
            raise FileNotFoundError(f"Missing required extension runtime file: {src}")
        clean_entries.append(rel)

    if not any(rel.startswith("icons/") and rel.endswith(".png") for rel in clean_entries):
        raise ValueError("No PNG icons found in extension/icons/")

    return clean_entries


def verify_archive(archive_path: Path, expected_entries: list[str]) -> None:
    with zipfile.ZipFile(archive_path, "r") as zf:
        names = zf.namelist()
        if any(
            name == "test"
            or name.startswith("test/")
            or "/test/" in name
            or name.endswith((".DS_Store", ".xpi", ".zip"))
            for name in names
        ):
            raise ValueError(f"Archive {archive_path} contains disallowed files: {names}")
        if sorted(names) != sorted(expected_entries):
            raise ValueError(
                f"Archive {archive_path} entries mismatch.\nExpected: {sorted(expected_entries)}\nActual:   {sorted(names)}"
            )


def package_extension(ext_dir: Path | None = None) -> tuple[Path, Path]:
    if ext_dir is None:
        ext_dir = Path(__file__).resolve().parent.parent / "extension"

    entries = validate_extension_dir(ext_dir)

    output_xpi = ext_dir / "multipad-firefox.xpi"
    output_zip = ext_dir / "multipad-extension.zip"

    for out_path in (output_xpi, output_zip):
        with zipfile.ZipFile(out_path, "w", zipfile.ZIP_DEFLATED) as zf:
            for rel in entries:
                src = ext_dir / rel
                info = zipfile.ZipInfo(filename=rel, date_time=DETERMINISTIC_DATE_TIME)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o644 << 16
                zf.writestr(info, src.read_bytes())

        verify_archive(out_path, entries)
        print(f"Created package: {out_path} ({out_path.stat().st_size} bytes, {len(entries)} files)")

    return output_xpi, output_zip


if __name__ == "__main__":
    try:
        package_extension()
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
