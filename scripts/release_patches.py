"""Build optional incremental attachments from two completed release bundles."""
import hashlib
import http.client
import io
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import zipfile

from scripts import release as r
from scripts import windows_maintenance as win


def _inventory(archive, expected):
    info = archive.getinfo(win.PREFIX + win.INVENTORY)
    if info.file_size > 2 * 1024 * 1024 or archive.getinfo(win.PREFIX + win.SIGNATURE).file_size != 384:
        raise ValueError("Missing signed inventory")
    body = archive.read(info)
    lines = body.decode("utf8").splitlines()
    if not lines or not lines[0].startswith(f"CineIsle-x64\t{expected}\t"):
        raise ValueError("Unexpected inventory version")
    entries = {}
    for line in lines[1:]:
        digest, size, name = line.split("\t")
        if name in entries or not re.fullmatch("[a-f0-9]{64}", digest):
            raise ValueError("Invalid inventory entry")
        entries[name] = (digest, int(size))
    return body, entries


def windows_patch(previous, current, output, base, target):
    # Never extract or run anything from the previous release. On installation
    # the signed inventories and the actual files must independently agree.
    with zipfile.ZipFile(previous) as old, zipfile.ZipFile(current) as new:
        old_body, old_files = _inventory(old, base)
        _, new_files = _inventory(new, target)
        with zipfile.ZipFile(output, "x") as patch:
            def write(name, data):
                # Stable ZIP timestamps keep draft retries byte-identical.
                patch.writestr(zipfile.ZipInfo(win.PREFIX + name), data, compress_type=zipfile.ZIP_DEFLATED)

            marker = "CineIsle-delta-v1\t" + hashlib.sha256(old_body).hexdigest() + "\n"
            write("delta.txt", marker.encode("ascii"))
            for name in (win.INVENTORY, win.SIGNATURE):
                write(name, new.read(win.PREFIX + name))
            for name, entry in new_files.items():
                if name != win.HELPER and old_files.get(name) == entry:
                    continue
                data = new.read(win.PREFIX + name)
                if (hashlib.sha256(data).hexdigest(), len(data)) != entry:
                    raise ValueError("Windows payload differs from its inventory")
                write(name, data)


def _regions(data):
    # ZipFile.open validates the local header and positions the underlying
    # stream at the compressed payload. Exclude headers, alignment and signatures.
    stream = io.BytesIO(data)
    regions = {}
    with zipfile.ZipFile(stream) as archive:
        for info in archive.infolist():
            if info.compress_size < 4096:
                continue
            with archive.open(info):
                start = stream.tell()
            if info.filename in regions or start + info.compress_size > len(data):
                raise ValueError("Invalid APK entry")
            regions[info.filename] = (start, info.compress_size)
    return regions


def android_patch(previous, current, output):
    old, new = previous.read_bytes(), current.read_bytes()
    entries = _regions(old)
    spans = []
    for name, (dest, length) in _regions(new).items():
        src, size = entries.get(name, (0, 0))
        if size == length and memoryview(old)[src:src+size] == memoryview(new)[dest:dest+length]:
            spans.append((dest, src, length))
    spans.sort()
    if len(spans) > 16384:
        raise ValueError("Too many reused regions")
    # Big-endian COPY records and literal gaps reconstruct the exact signed
    # APK, including its signing block. The client never re-zips or re-signs.
    with output.open("xb") as patch:
        patch.write(b"CINEAPK1" + hashlib.sha256(old).digest() + hashlib.sha256(new).digest())
        patch.write(struct.pack(">I", len(spans)))
        for span in spans:
            patch.write(struct.pack(">III", *span))
        position = 0
        for dest, _, length in spans:
            if dest < position:
                raise ValueError("Overlapping regions")
            patch.write(new[position:dest])
            position = dest + length
        patch.write(new[position:])


def previous_release(releases, target):
    """Use the newest published stable version strictly older than the target."""
    limit = tuple(map(int, r.version(target).split("-")[0].split(".")))
    candidates = {}
    for item in releases:
        if not isinstance(item, dict) or item.get("draft") is not False or item.get("prerelease") is not False:
            continue
        tag = item.get("tag_name", "")
        if not isinstance(tag, str) or len(tag) > 96:
            continue
        try:
            name = r.version(tag)
        except ValueError:
            continue
        if "-" in name:
            continue
        core = tuple(map(int, name.split(".")))
        if core < limit:
            candidates[core] = item
    return candidates[max(candidates)] if candidates else None


def fetch_previous(item, installer, folder):
    assets = [a for a in item["assets"] if isinstance(a, dict) and a.get("name") == installer]
    if len(assets) != 1:
        return None
    asset = assets[0]
    repo = os.environ["GITHUB_REPOSITORY"]
    url = f"https://github.com/{repo}/releases/download/{item['tag_name']}/{installer}"
    if (asset.get("state") != "uploaded" or asset.get("browser_download_url") != url
            or not isinstance(asset.get("size"), int) or not 0 < asset["size"] <= 512 * 1024 * 1024
            or not isinstance(asset.get("digest"), str)
            or not re.fullmatch("sha256:[0-9a-f]{64}", asset["digest"])):
        return None
    subprocess.run(["gh", "release", "download", item["tag_name"], "--repo",
                    repo, "--pattern", installer, "--dir", str(folder)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
    path = folder / installer
    if (path.is_symlink() or path.stat().st_size != asset["size"]
            or "sha256:" + r.sha(path) != asset["digest"]):
        raise ValueError("Previous package checksum mismatch")
    return path


def build(directory, tag, api=r.github, fetch=fetch_previous):
    r.verify(directory, r.FILES)
    if any(directory.glob("*.patch")):
        raise ValueError("Expected a fresh release directory")
    target = r.version(tag)
    files = list(r.FILES)
    try:
        previous = previous_release(api("GET", "releases?per_page=100"), tag)
    except (OSError, ValueError, RuntimeError, http.client.HTTPException):
        print("::warning::Previous release unavailable. Keeping full packages.")
        previous = None
    if previous is not None:
        base = r.version(previous["tag_name"])
        with tempfile.TemporaryDirectory(dir=directory.parent) as tmp:
            staging = Path(tmp)
            for installer in r.INSTALLERS:
                name = r.patch_name(installer, base)
                patch = staging / name
                full = directory / installer
                try:
                    old = fetch(previous, installer, staging)
                    if old is None:
                        continue
                    if installer == r.PLAYER:
                        windows_patch(old, full, patch, base, target)
                    else:
                        android_patch(old, full, patch)
                    if patch.stat().st_size >= full.stat().st_size:
                        continue
                except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError,
                        zipfile.BadZipFile):
                    print(f"::warning::No usable base for {installer}. Keeping the full package.")
                    continue
                patch.replace(directory / name)
                files.append(name)
    r.write_checksums(directory, files)
    return files


if __name__ == "__main__":
    destination = Path("release")
    result = build(destination, os.environ["RELEASE_TAG"])
    print(f"Prepared {len(result) - len(r.FILES)} incremental update(s).")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as output:
        print("sha256=" + r.sha(destination / r.CHECKSUMS), file=output)
