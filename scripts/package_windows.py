"""Package a portable Windows player and independently removable source files.

Run from a release build using lib/main.dart. No existing user installation,
browser profile, transfer, database or key is ever copied into the archives.
"""
import argparse
import hashlib
import re
from pathlib import Path
import zipfile

if __package__:
    from .windows_maintenance import add_helper
    from .package_plugins import package_plugins, selected_plugins
else:
    from windows_maintenance import add_helper
    from package_plugins import package_plugins, selected_plugins

REPO = Path(__file__).resolve().parents[1]
APP = REPO / "apps/player"
RELEASE = APP / "build/windows/x64/runner/Release"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def package(output):
    output.mkdir(parents=True, exist_ok=True)
    player = output / "CineIsle-Windows-x64.zip"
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
        for folder in ("plugins", "download"):
            # Directory entries should not change when packaging a build twice.
            entry = zipfile.ZipInfo(f"CineIsle/{folder}/")
            entry.create_system = 3
            entry.external_attr = (0o40755 << 16) | 0x10
            out.writestr(entry, b"")
        out.write(REPO / "docs/windows-portable.txt", "CineIsle/使用说明.txt")
        for notice in ("LICENSE", "NOTICE"):
            out.write(REPO / notice, "CineIsle/" + notice)
        out.write(ephemeral / ".plugin_symlinks/flutter_inappwebview_windows/LICENSE",
                  "CineIsle/third_party/flutter_inappwebview_windows-LICENSE.txt")
        version = re.search(r'^version: ([^+\s]+)', (APP / 'pubspec.yaml').read_text('utf8'), re.M)[1]
    # Reopen after central-directory normalization of Windows separators.
    with zipfile.ZipFile(player.with_suffix('.tmp'), 'a', zipfile.ZIP_DEFLATED, compresslevel=6) as out:
        add_helper(out, version)
    temp = player.with_suffix(".tmp")
    with zipfile.ZipFile(temp) as archive:
        if archive.testzip() is not None:
            raise ValueError("Archive validation failed")
    package_plugins(output, selected)
    temp.replace(player)
    print(player.name, sha(player))
    print("Windows runtime files", len(files), "independent plugins", len(selected))


if __name__ == "__main__":
    cli = argparse.ArgumentParser()
    cli.add_argument("--output", type=Path, default=REPO / "dist")
    package(cli.parse_args().output.resolve())

