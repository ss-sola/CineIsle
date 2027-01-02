"""Cross-check optional delta attachments, the Dart reader and the native updater."""
import base64
import io
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch
import zipfile

from scripts import release as r
from scripts import release_patches as patches
from scripts import windows_maintenance as win
from scripts.qa.test_release import COMMIT, FakeGitHub


def stable(tag):
    return {"tag_name": tag, "prerelease": False, "draft": False}


class PatchTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.bundle = self.root / "release"
        self.bundle.mkdir()
        self.next = self.bundle / r.INSTALLERS[1]
        self.old = self.root / "base.apk"
        self.patch = self.bundle / r.patch_name(self.next.name, "0.9.7")
        for name in r.FILES:
            (self.bundle / name).write_bytes(b"full package")
        for path, prefix in [(self.old, b"old"), (self.next, b"replacement")]:
            with zipfile.ZipFile(path, "w") as apk:
                apk.writestr("classes.dex", prefix * 500)
                apk.writestr("lib/video.so", b"reuse" * 9000)
                apk.writestr("assets/new", prefix * 100)
                apk.writestr("res/extra", b"resource" * 800)
                apk.comment = prefix
        r.write_checksums(self.bundle)

    def build(self):
        def fetch(item, name, folder):
            if name == r.PLAYER:
                raise OSError("Previous asset unavailable")
            return self.old if name == self.next.name else None

        return patches.build(self.bundle, "v0.9.8", lambda *_: [stable("v0.9.7")], fetch)

    def test_latest_earlier_stable_only(self):
        releases = [stable("v0.9.2"), stable("v0.9.10"), stable("v0.9.3"),
                    stable("0.9.11-rc.1"), stable("v0.10.0"), stable("bad"),
                    dict(stable("v0.9.11"), draft=True)]
        self.assertEqual(patches.previous_release(releases, "v0.10.0")["tag_name"], "v0.9.10")
        self.assertIsNone(patches.previous_release(releases, "0.9.2"))

    def test_unavailable_base_keeps_a_valid_full_release(self):
        def unavailable(*args):
            raise OSError("Unavailable")
        self.assertEqual(patches.build(self.bundle, "0.9.8", unavailable), list(r.FILES))
        r.verify(self.bundle, r.FILES)

    def test_only_download_one_exact_official_base_and_check_it(self):
        name = self.old.name
        repo = "ss-sola/CineIsle"
        entry = {"name": name, "size": self.old.stat().st_size, "state": "uploaded",
                 "browser_download_url": f"https://github.com/{repo}/releases/download/v0.9.7/{name}",
                 "digest": "sha256:" + r.sha(self.old)}
        item = dict(stable("v0.9.7"), assets=[entry])
        with patch.object(os, "environ", {"GITHUB_REPOSITORY": repo}), patch.object(subprocess, "run") as get:
            for assets in ([entry, entry], [dict(entry, browser_download_url="https://example.org/new")],
                           [dict(entry, digest=None)], [dict(entry, size=0)]):
                self.assertIsNone(patches.fetch_previous(dict(item, assets=assets), name, self.root))
            get.assert_not_called()
            self.assertEqual(patches.fetch_previous(item, name, self.root), self.old)
            get.assert_called_once()
            entry["digest"] = "sha256:" + "0" * 64
            with self.assertRaisesRegex(ValueError, "checksum"):
                patches.fetch_previous(item, name, self.root)

    def test_reordered_payload_is_identical(self):
        files = self.build()
        r.verify(self.bundle, files)
        self.assertEqual(files, [*r.FILES, self.patch.name])
        data = self.patch.read_bytes()
        self.assertLess(len(data), self.next.stat().st_size)
        self.assertEqual(data[:8], b"CINEAPK1")
        self.assertEqual(data[8:40].hex(), r.sha(self.old))
        self.assertEqual(data[40:72].hex(), r.sha(self.next))
        count, = struct.unpack_from(">I", data, 72)
        self.assertEqual(count, 2)
        old = self.old.read_bytes()
        result, index = bytearray(), 76 + count * 12
        for offset in range(76, index, 12):
            dest, src, size = struct.unpack_from(">III", data, offset)
            end = index + dest - len(result)
            result.extend(data[index:end])
            result.extend(old[src:src+size])
            index = end
        result.extend(data[index:])
        self.assertEqual(bytes(result), self.next.read_bytes())

    def test_no_shared_bytes_does_not_publish_a_larger_patch(self):
        with zipfile.ZipFile(self.old, "w") as apk:
            apk.writestr("lib/video.so", b"wrong" * 9000)
        self.assertEqual(self.build(), list(r.FILES))
        self.assertFalse(self.patch.exists())

    def test_publish_pins_checksums_and_retries_patch_assets(self):
        files = self.build()
        digest = r.sha(self.bundle / r.CHECKSUMS)
        api = FakeGitHub(files, base="v0.9.0")
        kwargs = dict(api=api, signed=True, windows_sha256=r.sha(self.bundle / r.PLAYER),
                      checksums_sha256=digest)
        api.fail_upload = self.patch.name
        with self.assertRaises(ConnectionError):
            r.publish("v0.9.8", COMMIT, self.bundle, **kwargs)
        self.assertTrue(api.draft["draft"])
        api.fail_upload = None
        r.publish("v0.9.8", COMMIT, self.bundle, **kwargs)
        self.assertEqual({a["name"] for a in api.draft["assets"]}, {*files, r.CHECKSUMS})
        self.assertFalse(api.draft["draft"])
        self.patch.write_bytes(b"modified")
        r.write_checksums(self.bundle, files)
        with self.assertRaisesRegex(ValueError, "manifest"):
            r.publish("v0.9.8", COMMIT, self.bundle, **kwargs)

    def test_unknown_patch_attachment_cannot_be_published(self):
        (self.bundle / "untrusted.patch").write_bytes(b"?")
        r.write_checksums(self.bundle, (*r.FILES, "untrusted.patch"))
        with self.assertRaises(ValueError):
            r.publish("v0.9.8", COMMIT, self.bundle, api=FakeGitHub(), signed=True,
                      windows_sha256=r.sha(self.bundle / r.PLAYER),
                      checksums_sha256=r.sha(self.bundle / r.CHECKSUMS))

    @unittest.skipUnless(shutil.which("dart") and (r.ROOT / ".dart_tool/package_config.json").exists(),
                         "Needs a resolved Dart workspace")
    def test_actual_dart_client_can_read_generated_apk_patch(self):
        self.build()
        subprocess.run([shutil.which("dart"), "tool/verify_apk_patch.dart", str(self.old),
                        str(self.patch), str(self.next)], cwd=r.ROOT / "apps/player", check=True, timeout=90)


@unittest.skipUnless(os.name == "nt", "Windows .NET maintenance runner")
class NativeUpdateTest(unittest.TestCase):
    def test_signed_overlay_full_fallback_and_preserved_files(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            compiler = Path(os.environ["SystemRoot"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
            source = root / "Player.cs"
            source.write_text('class Test { static void Main() { System.IO.File.WriteAllText('
                              '"launched.txt", "ok"); } }', encoding="ascii")
            player = root / "cineisle.exe"
            subprocess.run([str(compiler), "/nologo", "/target:winexe", "/out:" + str(player),
                            str(source)], check=True)
            key = subprocess.check_output(["openssl", "genpkey", "-algorithm", "RSA",
                                           "-pkeyopt", "rsa_keygen_bits:3072"], stderr=subprocess.DEVNULL)
            pin = subprocess.check_output(["openssl", "rsa", "-noout", "-modulus"],
                                          input=key).decode().strip().split("=", 1)[1]
            old, new = root / "old.zip", root / r.PLAYER
            shared = os.urandom(128 * 1024)
            for path, version, other in [(old, "0.9.7", "removed"), (new, "0.9.8", "added")]:
                env = dict(os.environ, SystemRoot=os.environ["SystemRoot"], CINEISLE_WINDOWS_RSA_MODULUS=pin)
                with patch.object(os, "environ", env):
                    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
                        z.write(player, win.PREFIX + "cineisle.exe")
                        z.writestr(win.PREFIX + "data/app.so", version.encode())
                        z.writestr(win.PREFIX + "data/" + other, b"file")
                        z.writestr(win.PREFIX + "video.dll", shared)
                    with zipfile.ZipFile(path, "a", zipfile.ZIP_DEFLATED) as z:
                        win.add_helper(z, version)
                    env["CINEISLE_WINDOWS_KEY_BASE64"] = base64.b64encode(key).decode()
                    win.sign(path, version)
            delta = root / r.patch_name(r.PLAYER, "0.9.7")
            patches.windows_patch(old, new, delta, "0.9.7", "0.9.8")
            with zipfile.ZipFile(delta) as z:
                self.assertNotIn("CineIsle/video.dll", z.namelist())
                self.assertIn("CineIsle/data/app.so", z.namelist())
            with zipfile.ZipFile(old) as z:
                z.extractall(root)  # Only the in-test fixture above.
            installed = root / "CineIsle"
            helper = installed / win.HELPER
            unchanged = installed / "video.dll"
            for user in ["plugins", "download"]:
                (installed / user).mkdir()
                (installed / user / "personal").write_bytes(b"mine")

            def check(file, version="0.9.8"):
                return subprocess.run([str(helper), "--check", str(file), version], timeout=15).returncode

            self.assertEqual(check(new), 0)
            cancelled = Path(str(delta) + ".cancel")
            cancelled.touch()
            self.assertEqual(check(delta), 2)
            self.assertFalse(list(installed.glob(".cineisle-*")))
            self.assertEqual((installed / "data/app.so").read_bytes(), b"0.9.7")
            cancelled.unlink()
            self.assertEqual(check(delta), 0)
            self.assertNotEqual(check(delta, "0.9.9"), 0)
            unchanged.write_bytes(b"user-edited")
            self.assertNotEqual(check(delta), 0)
            self.assertEqual(unchanged.read_bytes(), b"user-edited")
            unchanged.write_bytes(shared)
            before = unchanged.stat().st_ino
            original = delta.read_bytes()
            for bad in ["CineIsle/delta.txt", "CineIsle/data/app.so", "CineIsle/maintenance.sig"]:
                with zipfile.ZipFile(io.BytesIO(original)) as src, zipfile.ZipFile(delta, "w") as dst:
                    for item in src.namelist():
                        dst.writestr(item, b"broken" if item == bad else src.read(item))
                self.assertNotEqual(check(delta), 0)
            delta.write_bytes(original)
            worker = shutil.copyfile(helper, root / "worker.exe")
            subprocess.run([str(worker), "--worker", str(installed), "0", "0",
                            str(delta), "0.9.8"], check=True, timeout=20)
            for _ in range(50):
                if (installed / "launched.txt").exists():
                    break
                time.sleep(.1)
            self.assertEqual((installed / "launched.txt").read_text(), "ok")
            self.assertEqual(before, unchanged.stat().st_ino)
            self.assertEqual((installed / "data/app.so").read_bytes(), b"0.9.8")
            self.assertFalse((installed / "data/removed").exists())
            self.assertTrue((installed / "data/added").exists())
            for user in ["plugins", "download"]:
                self.assertEqual((installed / user / "personal").read_bytes(), b"mine")
            self.assertNotEqual(check(delta), 0)  # Already updated.
