"""Offline checks for release planning, packaging, and the publication boundary."""
import base64
import hashlib
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from scripts import release as r
from scripts import sign_android, windows_maintenance as maintenance


COMMIT = "a" * 40


class FakeGitHub:
    def __init__(self):
        self.commit = COMMIT
        self.master = COMMIT
        self.draft = None
        self.writes = []
        self.annotated = False
        self.fail_upload = None

    def __call__(self, method, path, data=None):
        if method == "GET":
            if path == "git/ref/heads/master":
                return {"object": {"type": "commit", "sha": self.master}}
            if path.startswith("git/ref/tags/"):
                if self.annotated:
                    return {"object": {"type": "tag", "sha": "tag123"}}
                return {"object": {"type": "commit", "sha": self.commit}}
            if path == "git/tags/tag123":
                return {"object": {"type": "commit", "sha": self.commit}}
            if path.startswith("releases?"):
                return [self.draft] if self.draft else []
            if path == "releases/123":
                return self.draft
        self.writes.append((method, path))
        if method == "POST" and path == "releases":
            if self.draft or not data["draft"]:
                raise AssertionError("Expected a single draft")
            self.draft = dict(data, id=123, assets=[], html_url="https://example.org/release")
        elif method == "POST" and path.startswith("releases/123/assets?name="):
            if self.fail_upload == data.name:
                raise ConnectionError("Upload interrupted")
            self.draft["assets"].append({
                "state": "uploaded", "name": data.name, "digest": "sha256:" + r.sha(data),
            })
        elif method == "PATCH" and path == "releases/123":
            if len(self.draft["assets"]) != len(r.FILES) + 1 or data["draft"]:
                raise AssertionError("Incomplete release")
            self.draft.update(data)
        else:
            raise AssertionError((method, path))
        return self.draft


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.artifacts = self.root / "artifacts"
        self.output = self.root / "out"
        self.api = FakeGitHub()
        for platform, files in [
            (r.WINDOWS, [r.PLAYER, r.PLUGINS]),
            (r.ANDROID, [*r.APKS, r.PLUGINS, "LICENSE", "NOTICE"]),
        ]:
            directory = self.artifacts / platform
            directory.mkdir(parents=True)
            for name in files:
                if name == r.PLUGINS:
                    with zipfile.ZipFile(directory / name, "w") as archive:
                        archive.writestr("plugins/01-example.json", b"{}")
                else:
                    (directory / name).write_bytes(name.encode())
            self.manifest(directory, files)

    @staticmethod
    def manifest(directory, files):
        (directory / r.CHECKSUMS).write_text(
            "".join(f"{r.sha(directory / f)}  {f}\n" for f in files), encoding="ascii")

    def test_supported_tags_and_checkout_version(self):
        self.assertEqual(r.version("0.10.1"), "0.10.1")
        self.assertEqual(r.version("v0.10.1-rc.1"), "0.10.1-rc.1")
        for tag in ["", "foo", "v1.2", "v01.2.3", "1.0.0-", "1.2.3-rc.01",
                    "v1.2.3\nfoo=bar", "1.2.3+5", "v1.2.3/other", "1.2.3;exit"]:
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                r.version(tag)
        spec = self.root / "apps/player/pubspec.yaml"
        guide = self.root / "docs/windows-portable.txt"
        for f in spec, guide:
            f.parent.mkdir(parents=True)
        spec.write_bytes(b"name: cineisle\nversion: 0.9.2+14\n")
        guide.write_bytes("映屿 CineIsle 0.9.2 · Windows\n说明\n".encode())
        r.set_version("v1.2.3-rc.1", self.root)
        self.assertIn("version: 1.2.3-rc.1+14", spec.read_text("utf8"))
        self.assertIn("CineIsle 1.2.3-rc.1 · Windows", guide.read_text("utf8"))

    def test_allowlist_and_corrupt_input(self):
        (self.artifacts / r.WINDOWS / "local.db").write_bytes(b"ignored")
        r.stage(self.artifacts, self.output)
        self.assertEqual({p.name for p in self.output.iterdir()}, {*r.FILES, r.CHECKSUMS})
        (self.artifacts / r.WINDOWS / r.PLAYER).write_bytes(b"damaged")
        with self.assertRaises(ValueError):
            r.stage(self.artifacts, self.root / "broken")

    def test_different_plugin_archives_do_not_ship(self):
        directory = self.artifacts / r.WINDOWS
        with zipfile.ZipFile(directory / r.PLUGINS, "w") as archive:
            archive.writestr("plugins/01-example.json", b'{"changed":true}')
        self.manifest(directory, [r.PLAYER, r.PLUGINS])
        with self.assertRaises(ValueError):
            r.stage(self.artifacts, self.output)

    def test_annotated_tag_publishes_once(self):
        self.api.annotated = True
        r.stage(self.artifacts, self.output)
        r.publish("v1.2.3", COMMIT, self.output, self.api, signed=True, windows_sha256=r.sha(self.output / r.PLAYER))
        self.assertFalse(self.api.draft["draft"])
        self.assertFalse(self.api.draft["prerelease"])
        self.assertEqual(len(self.api.writes), len(r.FILES) + 3)
        r.publish("v1.2.3", COMMIT, self.output, self.api, signed=True, windows_sha256=r.sha(self.output / r.PLAYER))
        self.assertEqual(len(self.api.writes), len(r.FILES) + 3)

    def test_retry_finishes_only_missing_assets_and_preserves_latest(self):
        r.stage(self.artifacts, self.output)
        self.api.fail_upload = r.PLUGINS
        with self.assertRaises(ConnectionError):
            r.publish("1.2.3-rc.1", COMMIT, self.output, self.api, signed=True, windows_sha256=r.sha(self.output / r.PLAYER))
        self.assertTrue(self.api.draft["draft"])
        self.api.fail_upload = None
        r.publish("1.2.3-rc.1", COMMIT, self.output, self.api, signed=True, windows_sha256=r.sha(self.output / r.PLAYER))
        self.assertTrue(self.api.draft["prerelease"])
        self.assertEqual(self.api.draft["make_latest"], "false")
        self.assertEqual(len(self.api.draft["assets"]), len(r.FILES) + 1)

    def test_disallow_unrelated_draft_or_moved_tag(self):
        r.stage(self.artifacts, self.output)
        self.api.draft = {"draft": True, "tag_name": "1.2.3", "body": "user-owned"}
        with self.assertRaises(ValueError):
            r.publish("1.2.3", COMMIT, self.output, self.api, signed=True, windows_sha256=r.sha(self.output / r.PLAYER))
        self.api.commit = "b" * 40
        with self.assertRaises(ValueError):
            r.publish("1.2.3", COMMIT, self.output, self.api, signed=True, windows_sha256=r.sha(self.output / r.PLAYER))
        self.assertFalse(self.api.writes)

    def test_tag_outside_master_cannot_create_a_draft(self):
        r.stage(self.artifacts, self.output)
        self.api.master = "b" * 40
        with self.assertRaisesRegex(ValueError, "master"):
            r.publish("v1.2.3", COMMIT, self.output, self.api, signed=True,
                      windows_sha256=r.sha(self.output / r.PLAYER))
        self.assertFalse(self.api.writes)

    def test_remote_mismatch_or_late_ref_move_leaves_draft(self):
        r.stage(self.artifacts, self.output)
        for failure in ("checksum", "tag", "master"):
            api = FakeGitHub()

            def interfere(method, path, data=None):
                result = api(method, path, data)
                if method == "POST" and isinstance(data, Path):
                    if failure == "checksum":
                        api.draft["assets"][0]["digest"] = "wrong"
                    elif failure == "master":
                        api.master = "b" * 40
                    else:
                        api.commit = "b" * 40
                return result

            with self.subTest(failure=failure), self.assertRaises(ValueError):
                r.publish("v1.2.3", COMMIT, self.output, interfere, signed=True, windows_sha256=r.sha(self.output / r.PLAYER))
            self.assertTrue(api.draft["draft"])
            self.assertNotIn(("PATCH", "releases/123"), api.writes)

    def test_incomplete_signing_never_falls_back_to_the_debug_key(self):
        r.stage(self.artifacts, self.output)
        with self.assertRaises(ValueError):
            sign_android.sign(self.output, {})
        with self.assertRaises(ValueError):
            r.publish("v1.2.3", COMMIT, self.output, self.api)
        self.assertFalse(self.api.writes)
        with self.assertRaises(ValueError):
            sign_android.sign(self.output, {"CINEISLE_ANDROID_KEY_ALIAS": "demo"})
        with self.assertRaises(ValueError):
            sign_android.sign(self.output, {"CINEISLE_ANDROID_KEYSTORE_BASE64": "invalid!",
                                           "CINEISLE_ANDROID_KEY_ALIAS": "demo",
                                           "CINEISLE_ANDROID_STORE_PASSWORD": "example"})
        r.verify(self.output, r.FILES)

    def test_configured_signing_note(self):
        r.stage(self.artifacts, self.output)
        r.publish("v1.2.3", COMMIT, self.output, self.api, signed=True, windows_sha256=r.sha(self.output / r.PLAYER))
        self.assertNotIn("临时开发签名", self.api.draft["body"])
        self.assertIn("固定签名", self.api.draft["body"])
        self.assertIn("7-8", self.api.draft["body"])

    def test_both_android_generations_are_required(self):
        self.assertEqual(len(r.APKS), 4)
        self.assertIn("CineIsle-Android-arm64-v8a.apk", r.FILES)
        self.assertIn("CineIsle-Android-7-8-x86_64.apk", r.FILES)
        (self.artifacts / r.ANDROID / "CineIsle-7-8-arm64-v8a.apk").unlink()
        with self.assertRaises(ValueError):
            r.stage(self.artifacts, self.output)

    def test_pinned_rotation_and_legacy_signatures(self):
        def pem(cert):
            encoded = base64.b64encode(cert).decode()
            return f"-----BEGIN CERTIFICATE-----\n{encoded}\n-----END CERTIFICATE-----\n"

        report = "Signer (API 28+):\n" + pem(b"new")
        legacy = report + "Verified using v2 scheme (APK Signature Scheme v2): true"
        modern = report + "Verified using v3 scheme (APK Signature Scheme v3): true"
        chain = ("Signer #1 in lineage:\n" + pem(b"old") +
                 "Has installed data capability: true\nHas permission capability    : true\n"
                 "Has shared UID capability: false\nHas rollback capability: false\n"
                 "Has auth capability: false\nSigner #2 in lineage:\n" + pem(b"new"))
        with patch.object(sign_android, "CURRENT", hashlib.sha256(b"new").hexdigest()), \
             patch.object(sign_android, "PREVIOUS", hashlib.sha256(b"old").hexdigest()):
            sign_android.verify_report(legacy, True)
            sign_android.verify_report(modern, False, chain)
            with self.assertRaises(ValueError):
                sign_android.verify_report(modern, True)
            for invalid in (modern.replace(pem(b"new"), pem(b"another")), modern + pem(b"extra"), ""):
                with self.assertRaises(ValueError):
                    sign_android.verify_report(invalid, False, chain)
            for invalid in (None, chain.replace("true", "false", 1),
                            chain.replace("    : true", "    : false"),
                            chain.replace("rollback capability: false", "rollback capability: true"),
                            chain.replace(pem(b"old"), pem(b"other"))):
                with self.assertRaises(ValueError):
                    sign_android.verify_report(modern, False, invalid)

    def test_wrong_rotation_proof_is_rejected_before_signing(self):
        config = {sign_android.PREFIX + key: "YQ==" for key in
                  ("KEYSTORE_BASE64", "KEY_ALIAS", "STORE_PASSWORD", "KEY_PASSWORD", "LINEAGE_BASE64")}
        with self.assertRaisesRegex(ValueError, "lineage"):
            sign_android.configuration(config)

    def test_publication_requires_the_exact_output_of_the_windows_signing_step(self):
        r.stage(self.artifacts, self.output)
        original = r.sha(self.output / r.PLAYER)
        with self.assertRaisesRegex(ValueError, "Windows package"):
            r.publish("v1.2.3", COMMIT, self.output, self.api, signed=True)
        (self.output / r.PLAYER).write_bytes(b"replacement")
        r.write_checksums(self.output)
        with self.assertRaisesRegex(ValueError, "Windows package"):
            r.publish("v1.2.3", COMMIT, self.output, self.api, signed=True, windows_sha256=original)
        self.assertFalse(self.api.writes)

    @unittest.skipUnless(shutil.which("openssl"), "OpenSSL is required only on signing runners")
    def test_windows_sign_and_verify_real_inventory_with_disposable_key(self):
        key = subprocess.check_output(["openssl", "genpkey", "-algorithm", "RSA",
                                       "-pkeyopt", "rsa_keygen_bits:3072"], stderr=subprocess.DEVNULL)
        pin = subprocess.check_output(["openssl", "rsa", "-noout", "-modulus"],
                                      input=key).decode().strip().split("=", 1)[1]
        public = self.root / "public.pem"
        public.write_bytes(subprocess.check_output(["openssl", "rsa", "-pubout"],
                                                    input=key, stderr=subprocess.DEVNULL))
        archive = self.root / r.PLAYER
        with zipfile.ZipFile(archive, "w") as z:
            z.writestr(maintenance.PREFIX + maintenance.HELPER, b"sample")
            z.writestr(maintenance.PREFIX + "data/app.so", b"application")
            body = maintenance.inventory(z, "0.9.7", pin)
            z.writestr(maintenance.PREFIX + maintenance.INVENTORY, body)
        with patch.dict(os.environ, {"CINEISLE_WINDOWS_RSA_MODULUS": pin,
                                     "CINEISLE_WINDOWS_KEY_BASE64": base64.b64encode(key).decode()}):
            with self.assertRaisesRegex(ValueError, "mismatch"):
                maintenance.sign(archive, "0.9.8")
            maintenance.sign(archive, "0.9.7")
        with zipfile.ZipFile(archive) as z:
            signature = self.root / "maintenance.sig"
            signature.write_bytes(z.read(maintenance.PREFIX + maintenance.SIGNATURE))
            self.assertEqual(signature.stat().st_size, 384)
        command = ["openssl", "dgst", "-sha256", "-verify", str(public), "-signature", str(signature)]
        for data, valid in [(body, True), (body + b"unexpected", False)]:
            result = subprocess.run(command, input=data, capture_output=True)
            self.assertEqual(result.returncode == 0, valid)

    def test_windows_inventory_never_includes_plugins_or_downloads(self):
        for name in ('plugins/user.json', 'download/cache', '../extra', 'data/../extra'):
            with self.subTest(name=name), zipfile.ZipFile(self.root / 'bad.zip', 'w') as archive:
                archive.writestr('CineIsle/' + name, b'not program data')
                with self.assertRaises(ValueError):
                    maintenance.inventory(archive, '1.0.0', '')

    def test_windows_signing_requires_public_pin(self):
        with patch.dict(os.environ, {'CINEISLE_WINDOWS_RSA_MODULUS': ''}):
            with self.assertRaisesRegex(ValueError, 'public key'):
                maintenance.sign(self.output / r.PLAYER, '1.0.0')

    def test_manual_run_cannot_publish_even_when_dispatched_from_a_tag(self):
        env = dict(os.environ, GITHUB_EVENT_NAME="workflow_dispatch",
                   GITHUB_REF="refs/tags/v1.2.3", RELEASE_TAG="v1.2.3")
        result = subprocess.run([sys.executable, str(r.ROOT / "scripts/release.py"), "publish"],
                                env=env, cwd=self.root, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"Publication requires a tag push", result.stderr)


if __name__ == "__main__":
    unittest.main()
