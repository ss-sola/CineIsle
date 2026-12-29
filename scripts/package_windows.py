"""Package a portable Windows player and independently removable source files.

Run from a release build using lib/main.dart. No existing user installation,
browser profile, transfer, database or key is ever copied into the archives.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import zipfile

REPO = Path(__file__).resolve().parents[1]
APP = REPO / "apps/player"
RELEASE = APP / "build/windows/x64/runner/Release"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def selected_plugins():
    selected = json.loads((REPO / "plugins/distribution.json").read_text(encoding="utf8"))
    if not isinstance(selected, list) or not 1 <= len(selected) <= 64:
        raise ValueError("Invalid deployment list")
    seen = set()
    for i, folder in enumerate(selected, 1):
        if not re.fullmatch("[a-z0-9-]{1,40}", folder):
            raise ValueError("Invalid plugin directory")
        source = REPO / "plugins" / folder / "plugin.json"
        data = json.loads(source.read_text(encoding="utf8"))
        if set(data) != {"manifest", "rules"} or data["manifest"]["type"] != "web":
            raise ValueError("Only complete website adapters belong in this distribution")
        m = data["manifest"]
        if "permissions" in m or m.get("capabilities") != ["search", "detail", "play"]:
            raise ValueError("Missing required playback capabilities or obsolete manifest")
        if m.get("play", {}).get("kind") != "media" or not all(
                data["rules"].get(k) for k in ("card", "heading", "episode", "episodePath")):
            raise ValueError("Missing search, episode or media extraction rules")
        key = m["id"]
        if key in seen or source.stat().st_size > 256 * 1024:
            raise ValueError("Duplicate or oversized plugin")
        seen.add(key)
        yield f"plugins/{i:02d}-{folder}.json", source, data["manifest"]


def package(output):
    output.mkdir(parents=True, exist_ok=True)
    player = output / "CineIsle-Windows-x64.zip"
    adapters = output / "CineIsle-plugins.zip"
    selected = list(selected_plugins())
    ephemeral = APP / "windows/flutter/ephemeral"
    settings = (ephemeral / "generated_config.cmake").read_text(encoding="utf8")
    if '"FLUTTER_TARGET=lib/main.dart"' not in settings.replace("\\", "/"):
        raise ValueError("Rebuild with --target=lib/main.dart")
    binary = (RELEASE / "data/app.so").read_bytes()
    if b"cineisle.sqlite" not in binary or any(s in binary for s in (
        b"CINE_CHECK_DIR", b"CINE_SITE_DIR", b"assets/sources.json",
        b"assets/sample.json", b"assets/open_catalogs.json",
    )):
        raise ValueError("Unexpected build target or bundled data")
    for _, _, manifest in selected:
        if manifest["baseUrl"].split("/")[2].encode("ascii") in binary:
            raise ValueError("A plugin hostname was compiled into the player")
    files = [RELEASE / "cineisle.exe", *sorted(RELEASE.glob("*.dll"))]
    files += sorted(f for f in (RELEASE / "data").rglob("*") if f.is_file())
    for file in files:
        if file.is_symlink() or file.suffix.lower() in {
            ".mp4", ".m4s", ".m3u8", ".mpd", ".db", ".sqlite", ".part", ".log"
        } or file.name in {"sources.json", "sample.json", "open_catalogs.json", "art.webp"}:
            raise ValueError(f"Rejected runtime file {file.name}")
    for core in ("cineisle.exe", "data/app.so", "data/icudtl.dat", "flutter_windows.dll",
                 "flutter_inappwebview_windows_plugin.dll", "libmpv-2.dll"):
        if RELEASE / core not in files:
            raise ValueError(f"Missing runtime {core}")
    with zipfile.ZipFile(player.with_suffix(".tmp"), "w", zipfile.ZIP_DEFLATED, compresslevel=6) as out:
        for file in files:
            out.write(file, "CineIsle/" + file.relative_to(RELEASE).as_posix())
        out.writestr("CineIsle/plugins/", b"")
        out.writestr("CineIsle/download/", b"")
        out.write(REPO / "docs/windows-portable.txt", "CineIsle/使用说明.txt")
        out.write(ephemeral / ".plugin_symlinks/flutter_inappwebview_windows/LICENSE",
                  "CineIsle/third_party/flutter_inappwebview_windows-LICENSE.txt")
    with zipfile.ZipFile(adapters.with_suffix(".tmp"), "w", zipfile.ZIP_DEFLATED) as out:
        for name, path, _ in selected:
            out.write(path, name)
    for target in (player, adapters):
        temp = target.with_suffix(".tmp")
        with zipfile.ZipFile(temp) as archive:
            if archive.testzip() is not None:
                raise ValueError("Archive validation failed")
        temp.replace(target)
        print(target.name, sha(target))
    print("Windows runtime files", len(files), "independent plugins", len(selected))


if __name__ == "__main__":
    cli = argparse.ArgumentParser()
    cli.add_argument("--output", type=Path, default=REPO / "dist")
    package(cli.parse_args().output.resolve())

