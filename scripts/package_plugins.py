"""Build the external plugin archive without any platform build outputs."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import zipfile

REPO = Path(__file__).resolve().parents[1]


def selected_plugins():
    selected = json.loads((REPO / "plugins/distribution.json").read_text(encoding="utf8"))
    if not isinstance(selected, list) or not 1 <= len(selected) <= 64:
        raise ValueError("Invalid deployment list")
    seen = set()
    for i, folder in enumerate(selected, 1):
        if not re.fullmatch("[a-z0-9-]{1,40}", folder):
            raise ValueError("Invalid plugin directory")
        source = REPO / "plugins" / folder / "plugin.json"
        if source.is_symlink() or source.parent.is_symlink() or not source.is_file():
            raise ValueError("Expected a regular plugin file")
        raw = source.read_bytes()
        if len(raw) > 256 * 1024:
            raise ValueError("Oversized plugin")
        data = json.loads(raw.decode("utf8"))
        if set(data) != {"manifest", "rules"} or data["manifest"]["type"] != "web":
            raise ValueError("Only complete website adapters belong in this distribution")
        m = data["manifest"]
        if "permissions" in m or m.get("capabilities") != ["search", "detail", "play"]:
            raise ValueError("Missing required playback capabilities or obsolete manifest")
        if m.get("play", {}).get("kind") != "media" or not all(
                data["rules"].get(k) for k in ("card", "heading", "episode", "episodePath")):
            raise ValueError("Missing search, episode or media extraction rules")
        key = m["id"]
        if key in seen:
            raise ValueError("Duplicate plugin ID")
        seen.add(key)
        yield f"plugins/{i:02d}-{folder}.json", raw, data["manifest"]


def package_plugins(output, selected):
    output.mkdir(parents=True, exist_ok=True)
    path = output / "CineIsle-plugins.zip"
    temporary = path.with_suffix(".tmp")
    with zipfile.ZipFile(temporary, "w") as archive:
        for name, raw, _ in selected:
            # Keep the archive identical for checkouts with different mtimes.
            info = zipfile.ZipInfo(name)
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            archive.writestr(info, raw, compress_type=zipfile.ZIP_DEFLATED)
    with zipfile.ZipFile(temporary) as archive:
        if archive.testzip() is not None or archive.namelist() != [p[0] for p in selected]:
            raise ValueError("Plugin archive validation failed")
    temporary.replace(path)
    print(path.name, hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == "__main__":
    cli = argparse.ArgumentParser()
    cli.add_argument("--output", type=Path, default=REPO / "dist")
    package_plugins(cli.parse_args().output.resolve(), list(selected_plugins()))
