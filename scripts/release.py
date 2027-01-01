"""Prepare versioned builds and publish only verified CineIsle artifacts."""
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ANDROID = "CineIsle-Android"
WINDOWS = "CineIsle-Windows-and-plugins"
PLAYER = "CineIsle-Windows-x64.zip"
PLUGINS = "CineIsle-plugins.zip"
CHECKSUMS = "SHA256SUMS.txt"
ABIS = ("arm64-v8a", "x86_64")
APKS = {f"CineIsle-{tier}{abi}.apk": f"CineIsle-Android-{tier}{abi}.apk"
        for tier in ("", "7-8-") for abi in ABIS}
FILES = (*APKS.values(), PLAYER, PLUGINS)
VERSION = re.compile(r"^version: ([^\s+]+)(\+\d+)?[ \t]*$", re.MULTILINE)


def version(tag):
    name = tag.removeprefix("v")
    part = r"(?:0|[1-9][0-9]*)"
    if not re.fullmatch(rf"{part}\.{part}\.{part}(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?", name):
        raise ValueError("Expected v1.2.3, 1.2.3 or a prerelease such as v1.2.3-rc.1")
    for identifier in name.partition("-")[2].split("."):
        if identifier.isdecimal() and len(identifier) > 1 and identifier.startswith("0"):
            raise ValueError("Prerelease numbers cannot have leading zeros")
    return name


def set_version(tag, root=ROOT):
    """Change only the runner's checkout. Keep the project's +build number."""
    name = version(tag)
    spec = root / "apps/player/pubspec.yaml"
    text, count = VERSION.subn(lambda m: "version: " + name + (m[2] or ""),
                               spec.read_text("utf8"))
    if count != 1:
        raise ValueError("Expected one Flutter app version")
    guide = root / "docs/windows-portable.txt"
    title, separator, rest = guide.read_text("utf8").partition("\n")
    title, count = re.subn(r"(?<=CineIsle )\S+", name, title)
    if count != 1:
        raise ValueError("Missing portable guide version")
    spec.write_bytes(text.encode())
    guide.write_bytes((title + separator + rest).encode())


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify(directory, expected):
    manifest = directory / CHECKSUMS
    if manifest.is_symlink() or not manifest.is_file():
        raise ValueError("Missing checksums")
    seen = set()
    for line in manifest.read_text("ascii").splitlines():
        digest, _, name = line.partition("  ")
        if name not in expected or name in seen:
            raise ValueError("Unexpected or repeated checksum entry")
        path = directory / name
        if path.is_symlink() or not path.is_file() or not path.stat().st_size or sha(path) != digest:
            raise ValueError(f"Missing or damaged artifact: {name}")
        seen.add(name)
    if seen != set(expected):
        raise ValueError("Incomplete checksums")


def stage(artifacts, output):
    android, windows = artifacts / ANDROID, artifacts / WINDOWS
    verify(android, {*APKS, PLUGINS, "LICENSE", "NOTICE"})
    verify(windows, {PLAYER, PLUGINS})
    # Compare files, not ZIP metadata or the compression library version.
    with zipfile.ZipFile(android / PLUGINS) as a, zipfile.ZipFile(windows / PLUGINS) as w:
        if not a.namelist() or a.namelist() != w.namelist() or any(
            a.read(key) != w.read(key) for key in a.namelist()
        ):
            raise ValueError("Android and Windows plugins differ")
    output.mkdir(parents=True, exist_ok=False)
    for original, final in APKS.items():
        shutil.copyfile(android / original, output / final)
    shutil.copyfile(windows / PLAYER, output / PLAYER)
    shutil.copyfile(android / PLUGINS, output / PLUGINS)
    write_checksums(output)


def write_checksums(output):
    checksums = "".join(f"{sha(output / name)}  {name}\n" for name in sorted(FILES))
    (output / CHECKSUMS).write_bytes(checksums.encode("ascii"))
    verify(output, FILES)


def github(method, path, payload=None):
    """Send the job token only to the two fixed GitHub endpoints. Never follow redirects."""
    file = isinstance(payload, Path)
    host = "uploads.github.com" if file else "api.github.com"
    body = payload.read_bytes() if file else json.dumps(payload).encode() if payload else None
    content_type = {".zip": "application/zip", ".apk": "application/vnd.android.package-archive",
                    ".txt": "text/plain"}[payload.suffix] if file else "application/json"
    headers = {"Authorization": "Bearer " + os.environ["GH_TOKEN"],
               "Accept": "application/vnd.github+json", "User-Agent": "CineIsle-release",
               "Content-Type": content_type}
    connection = http.client.HTTPSConnection(host, timeout=300)
    try:
        connection.request(method, f"/repos/{os.environ['GITHUB_REPOSITORY']}/{path}", body, headers)
        response = connection.getresponse()
        data = response.read()
        if not 200 <= response.status < 300:
            raise RuntimeError(f"GitHub {method} {path}: HTTP {response.status}")
        return json.loads(data)
    finally:
        connection.close()


def find_release(api, tag):
    page = 1
    while True:
        items = api("GET", f"releases?per_page=100&page={page}")
        for item in items:
            if item["tag_name"] == tag:
                return item
        if len(items) < 100:
            return None
        page += 1


def check_tag(api, tag, commit):
    master = api("GET", "git/ref/heads/master")["object"]
    if master["type"] != "commit" or master["sha"] != commit:
        raise ValueError("Release tags must point at the current master commit")
    obj = api("GET", f"git/ref/tags/{tag}")["object"]
    while obj["type"] == "tag":  # Annotated tags point to tag objects.
        obj = api("GET", "git/tags/" + obj["sha"])["object"]
    if obj["type"] != "commit" or obj["sha"] != commit:
        raise ValueError("The tag no longer matches the tested commit")


def publish(tag, commit, directory, api=github, signed=False, windows_sha256=None):
    if not signed:
        raise ValueError("A verified Android release signature is required")
    name = version(tag)
    prerelease = "-" in name
    verify(directory, FILES)
    # Compare the downloaded asset to the signing job's output, independent
    # of the checksum file that travelled in the same archive.
    if windows_sha256 != sha(directory / PLAYER):
        raise ValueError("Windows package differs from the verified signing result")
    check_tag(api, tag, commit)
    marker = f"<!-- cineisle-release:{commit} -->"
    release = find_release(api, tag)
    if release and not release["draft"]:
        print(f"{tag} already published. Leaving existing files unchanged.")
        return
    if release and (marker not in (release["body"] or "") or release["target_commitish"] != commit):
        raise ValueError("An unrelated draft already exists. Leaving it unchanged.")
    if not release:
        release = api("POST", "releases", {
            "tag_name": tag, "target_commitish": commit, "name": f"CineIsle {name}",
            "draft": True, "prerelease": prerelease, "generate_release_notes": True,
            "body": "### 安装与更新\n\n"
                    "- Windows x64 请完整解压 `CineIsle-Windows-x64.zip`，运行 `CineIsle/cineisle.exe`。\n"
                    "- Windows 应用内更新会核对发布签名。请保留 `maintenance.txt`、`maintenance.sig` 和 `CineIsleMaintenance.exe`。旧版首次升级请手动安装。\n"
                    "- Android 手机通常选择 `arm64-v8a`，x86_64 模拟器选择 `x86_64`。"
                    "Android 9 及以上请选择普通 APK，支持从官方 v0.9.2 轮换到项目固定签名。\n"
                    "- Android 7 和 8 请下载文件名带 `7-8` 的兼容包。首次切换签名请先备份数据。\n"
                    "- 请勿用 Actions 临时签名的测试包覆盖已安装的正式版本。\n"
                    "- 片源独立安装。在「片源 → 添加片源」中导入 `CineIsle-plugins.zip`。\n"
                    "- 用 `SHA256SUMS.txt` 校验下载文件。\n\n" + marker,
        })
    endpoint = f"releases/{release['id']}"
    expected = {n: "sha256:" + sha(directory / n) for n in (*FILES, CHECKSUMS)}

    def verified_assets():
        current = api("GET", endpoint)
        if not current["draft"] or current["tag_name"] != tag:
            raise ValueError("Draft changed during upload")
        found = set()
        for asset in current["assets"]:
            key = asset["name"]
            if (key not in expected or key in found or asset["state"] != "uploaded"
                    or asset.get("digest") != expected[key]):
                raise ValueError("Conflicting or incomplete assets. Leaving draft unpublished.")
            found.add(key)
        return found

    existing = verified_assets()
    for key in expected:
        if key not in existing:
            api("POST", f"{endpoint}/assets?name={key}", directory / key)
    if verified_assets() != set(expected):
        raise ValueError("Incomplete release, kept as a draft")
    check_tag(api, tag, commit)
    result = api("PATCH", endpoint, {"draft": False, "prerelease": prerelease,
                                     "make_latest": "false" if prerelease else "legacy"})
    if result["draft"]:
        raise RuntimeError("Release is still a draft")
    print(result["html_url"])


if __name__ == "__main__":
    command, = sys.argv[1:]
    tag = os.environ.get("RELEASE_TAG", "")
    if command == "plan":
        if not tag:
            tag = "v" + VERSION.search((ROOT / "apps/player/pubspec.yaml").read_text("utf8"))[1]
        version(tag)
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as output:
            print("tag=" + tag, file=output)
    elif command == "check-tag":
        version(tag)
        if os.environ["GITHUB_EVENT_NAME"] != "push" or os.environ["GITHUB_REF"] != "refs/tags/" + tag:
            raise ValueError("Release checks require a tag push")
        commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        check_tag(github, tag, commit)
    elif command == "set-version":
        set_version(tag)
    elif command == "stage":
        stage(Path("artifacts"), Path("release"))
    elif command == "sign-windows":
        import windows_maintenance
        output = Path('release')
        verify(output, FILES)
        windows_maintenance.sign(output / PLAYER, version(tag))
        write_checksums(output)
        digest = sha(output / PLAYER)
        if "GITHUB_OUTPUT" in os.environ:
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as output_file:
                print("sha256=" + digest, file=output_file)
        print(f"Verified signed Windows inventory for {tag}. Package SHA-256 {digest}")
    elif command == "publish":
        if os.environ["GITHUB_EVENT_NAME"] != "push" or os.environ["GITHUB_REF"] != "refs/tags/" + tag:
            raise ValueError("Publication requires a tag push")
        publish(tag, os.environ["TESTED_COMMIT"], Path("release"),
                signed=os.environ.get("SIGNED_APKS") == "true",
                windows_sha256=os.environ.get("SIGNED_WINDOWS_SHA256"))
    else:
        raise ValueError("Unknown release command")
