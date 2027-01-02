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
INSTALLERS = (PLAYER, *APKS.values())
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


def patch_name(installer, base):
    if installer not in INSTALLERS or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", base):
        raise ValueError("Invalid patch base or installer")
    return f"{Path(installer).stem}-from-{version(base)}.patch"


def write_checksums(output, files=FILES):
    checksums = "".join(f"{sha(output / name)}  {name}\n" for name in sorted(files))
    (output / CHECKSUMS).write_bytes(checksums.encode("ascii"))
    verify(output, files)


def github(method, path, payload=None, *, timeout=300):
    """Send the job token only to the two fixed GitHub endpoints. Never follow redirects."""
    file = isinstance(payload, Path)
    host = "uploads.github.com" if file else "api.github.com"
    body = payload.read_bytes() if file else json.dumps(payload).encode() if payload else None
    content_type = {".zip": "application/zip", ".apk": "application/vnd.android.package-archive",
                    ".patch": "application/octet-stream",
                    ".txt": "text/plain"}[payload.suffix] if file else "application/json"
    headers = {"Authorization": "Bearer " + os.environ["GH_TOKEN"],
               "Accept": "application/vnd.github+json", "User-Agent": "CineIsle-release",
               "Content-Type": content_type}
    connection = http.client.HTTPSConnection(host, timeout=timeout)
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


def core(tag):
    return tuple(map(int, version(tag).split("-", 1)[0].split(".")))


def head(api, branch):
    obj = api("GET", f"git/ref/heads/{branch}")["object"]
    if obj["type"] != "commit":
        raise ValueError(f"Missing {branch} commit")
    return obj["sha"]


def version_tags(api):
    """GitHub lists the target commit for both annotated and lightweight tags."""
    tags = {}
    page = 1
    while True:
        items = api("GET", f"tags?per_page=100&page={page}")
        for item in items:
            try:
                version(item["name"])
            except ValueError:
                continue
            tags[item["name"]] = item["commit"]["sha"]
        if len(items) < 100:
            return tags
        page += 1


def master_base(api, tags, commit):
    stable = [tag for tag, sha in tags.items() if sha == commit and "-" not in tag]
    series = [tag for tag in stable if core(tag)[2] == 0]
    if len(series) == 1:
        return core(series[0])
    # Before the branch split master was initialized at an already published
    # patch (v0.9.7). A new, unverified patch tag must never establish a line.
    if not series:
        published = []
        for tag in stable:
            release = find_release(api, tag)
            if release and not release["draft"] and not release["prerelease"]:
                published.append(tag)
        if len(published) == 1:
            return core(published[0])
    raise ValueError("Expected one stable version on the previous master commit")


def check_series(base, target):
    if target[:2] <= base[:2]:
        raise ValueError("master must advance at least the minor version")
    if target[0] > base[0] and target[1] != 0:
        raise ValueError("A major release must reset the minor version to zero")


def master_candidate(api, tags, previous, requested):
    base = master_base(api, tags, previous)
    target = core(requested)
    if target[:2] <= base[:2]:
        return f"v{base[0]}.{base[1] + 1}.0"
    if target[2] or "-" in requested:
        raise ValueError("A new master series must start with a stable X.Y.0")
    check_series(base, target)
    return "v" + version(requested)


def master_parent(api, commit):
    parents = api("GET", f"git/commits/{commit}")["parents"]
    if len(parents) != 1:
        raise ValueError("A master release requires a single squash commit")
    return parents[0]["sha"]


def check_name(tags, tag, commit):
    name = version(tag)
    for other in (name, "v" + name):
        if other in tags and (other != tag or tags[other] != commit):
            raise ValueError(f"Version {name} is already tagged")
    if commit and "-" not in name and core(tag)[2] == 0 and any(
        sha == commit and "-" not in key and key != tag for key, sha in tags.items()
    ):
        raise ValueError("This master commit already has another stable version")


def tag_master(api, commit, previous, requested):
    if head(api, "master") != commit or master_parent(api, commit) != previous:
        raise ValueError("Expected the new master tip and its previous commit")
    tags = version_tags(api)
    tag = master_candidate(api, tags, previous, requested)
    check_name(tags, tag, commit)
    if tag not in tags:
        # Create only. Never force, replace or delete an existing tag.
        api("POST", "git/refs", {"ref": "refs/tags/" + tag, "sha": commit})
    check_tag(api, tag, commit)
    return tag


def check_tag(api, tag, commit, *, allow_dev_advance=False):
    number = core(tag)
    branch = "master" if number[2] == 0 else "dev/master"
    tip = head(api, branch)
    if tip != commit:
        if not allow_dev_advance or branch != "dev/master":
            raise ValueError(f"Release tag {tag} must point at the current {branch} commit")
        # The plan already checked the exact tip. Only a fast-forward of the
        # development branch may occur while the tested patch is being built.
        comparison = api("GET", f"compare/{commit}...{tip}?per_page=1")
        if comparison["status"] != "ahead" or comparison["merge_base_commit"]["sha"] != commit:
            raise ValueError("The tested patch is no longer part of dev/master")
    obj = api("GET", f"git/ref/tags/{tag}")["object"]
    while obj["type"] == "tag":  # Annotated tags point to tag objects.
        obj = api("GET", "git/tags/" + obj["sha"])["object"]
    if obj["type"] != "commit" or obj["sha"] != commit:
        raise ValueError("The tag no longer matches the tested commit")
    tags = version_tags(api)
    check_name(tags, tag, commit)
    if branch == "master":
        base = master_base(api, tags, master_parent(api, commit))
        check_series(base, number)
    else:
        base = master_base(api, tags, head(api, "master"))
        if number[:2] != base[:2] or number <= base:
            raise ValueError("dev/master can only advance the patch of the current master series")
        for key in tags:
            if key != tag and "-" not in key:
                existing = core(key)
                if existing[:2] == base[:2] and existing >= number:
                    raise ValueError("Patch version must advance the current release line")


def check_push(ref, tag):
    if os.environ.get("GITHUB_EVENT_NAME") != "push" or not (
        ref == "refs/tags/" + tag or
        (ref == "refs/heads/master" and core(tag)[2] == 0 and "-" not in tag)
    ):
        raise ValueError("Publication requires a tag push or a master merge")


def app_version():
    value = VERSION.search((ROOT / "apps/player/pubspec.yaml").read_text("utf8"))
    if not value:
        raise ValueError("Missing Flutter app version")
    return version(value[1])


def release_notes(tag, root=ROOT):
    """The hidden draft marker is appended separately from the public summary."""
    name = version(tag)
    sections = {}
    active = None
    for line in (root / "CHANGELOG.md").read_text("utf8").splitlines():
        if line.startswith("## "):
            active = line[3:].strip().removeprefix("v")
            sections[active] = []
        elif active is not None and line.startswith("- "):
            sections[active].append(line.strip())
    notes = sections.get(name, sections.get("未发布", []))
    return "\n".join(notes[:3]) or f"映屿 {name} 已发布。"


def publish(tag, commit, directory, api=github, signed=False, windows_sha256=None,
            checksums_sha256=None):
    if not signed:
        raise ValueError("A verified Android release signature is required")
    name = version(tag)
    prerelease = "-" in name
    patches = sorted(p.name for p in directory.glob("*.patch"))
    if patches or checksums_sha256 is not None:
        if checksums_sha256 != sha(directory / CHECKSUMS):
            raise ValueError("Release manifest differs from the verified bundle")
    if patches:
        base = patches[0].rpartition("-from-")[2].removesuffix(".patch")
        allowed = {patch_name(installer, base) for installer in INSTALLERS}
        if not set(patches) <= allowed:
            raise ValueError("Unexpected patch attachment")
    files = (*FILES, *patches)
    verify(directory, files)
    # Compare the downloaded asset to the signing job's output, independent
    # of the checksum file that travelled in the same archive.
    if windows_sha256 != sha(directory / PLAYER):
        raise ValueError("Windows package differs from the verified signing result")
    check_tag(api, tag, commit, allow_dev_advance=True)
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
            "draft": True, "prerelease": prerelease, "generate_release_notes": False,
            "body": release_notes(name) + "\n\n" + marker,
        })
    endpoint = f"releases/{release['id']}"
    expected = {n: "sha256:" + sha(directory / n) for n in (*files, CHECKSUMS)}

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
    check_tag(api, tag, commit, allow_dev_advance=True)
    result = api("PATCH", endpoint, {"draft": False, "prerelease": prerelease,
                                     "make_latest": "false" if prerelease else "legacy"})
    if result["draft"]:
        raise RuntimeError("Release is still a draft")
    print(result["html_url"])


if __name__ == "__main__":
    command, = sys.argv[1:]
    tag = os.environ.get("RELEASE_TAG", "")
    if command == "tag-master":
        if os.environ["GITHUB_EVENT_NAME"] != "push" or os.environ["GITHUB_REF"] != "refs/heads/master":
            raise ValueError("Only a master merge can create a release tag")
        event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text("utf8"))
        commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        if event["created"] or event["deleted"] or event["forced"] or event["after"] != commit:
            raise ValueError("Not a regular update to master")
        tag = tag_master(github, commit, event["before"], app_version())
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as output:
            print("tag=" + tag, file=output)
    elif command == "plan":
        if os.environ.get("GITHUB_EVENT_NAME") == "pull_request" and os.environ.get("GITHUB_BASE_REF") == "master":
            tags = version_tags(github)
            tag = master_candidate(github, tags, head(github, "master"), app_version())
            check_name(tags, tag, None)
            print(f"Planned master release: {tag}")
        elif not tag:
            tag = "v" + app_version()
        version(tag)
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as output:
            print("tag=" + tag, file=output)
    elif command in ("check-tag", "recheck-tag"):
        check_push(os.environ["GITHUB_REF"], tag)
        commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        check_tag(github, tag, commit, allow_dev_advance=command == "recheck-tag")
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
        check_push(os.environ["GITHUB_REF"], tag)
        publish(tag, os.environ["TESTED_COMMIT"], Path("release"),
                signed=os.environ.get("SIGNED_APKS") == "true",
                windows_sha256=os.environ.get("SIGNED_WINDOWS_SHA256"),
                checksums_sha256=os.environ["BUNDLE_CHECKSUMS_SHA256"])
    else:
        raise ValueError("Unknown release command")
