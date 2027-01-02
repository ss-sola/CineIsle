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
PREVIOUS = "c" * 40


class FakeGitHub:
    def __init__(self, files=r.FILES, base="v1.2.0"):
        self.files = files
        self.commit = COMMIT
        self.master = PREVIOUS
        self.dev = COMMIT
        self.dev_base = PREVIOUS
        self.parents = [PREVIOUS]
        self.tags = {base: PREVIOUS}
        self.published = []
        self.draft = None
        self.writes = []
        self.annotated = False
        self.fail_upload = None

    def __call__(self, method, path, data=None):
        if method == "GET":
            if path == "git/ref/heads/master":
                return {"object": {"type": "commit", "sha": self.master}}
            if path == "git/ref/heads/dev/master":
                return {"object": {"type": "commit", "sha": self.dev}}
            if path == f"compare/{COMMIT}...{self.dev}?per_page=1":
                return {"status": "ahead" if self.dev_base == COMMIT else "diverged",
                        "merge_base_commit": {"sha": self.dev_base}}
            if path == f"git/commits/{self.master}":
                return {"parents": [{"sha": sha} for sha in self.parents]}
            if path.startswith("tags?per_page=100&page="):
                start = (int(path.split("=")[-1]) - 1) * 100
                return [{"name": name, "commit": {"sha": sha}}
                        for name, sha in list(self.tags.items())[start:start + 100]]
            if path.startswith("git/ref/tags/"):
                if self.annotated:
                    return {"object": {"type": "tag", "sha": "tag123"}}
                tag = path.removeprefix("git/ref/tags/")
                return {"object": {"type": "commit", "sha": self.tags.get(tag, self.commit)}}
            if path == "git/tags/tag123":
                return {"object": {"type": "commit", "sha": self.commit}}
            if path.startswith("releases?"):
                return self.published + ([self.draft] if self.draft else [])
            if path == "releases/123":
                return self.draft
        self.writes.append((method, path))
        if method == "POST" and path == "git/refs":
            name = data["ref"].removeprefix("refs/tags/")
            if name in self.tags:
                raise AssertionError("Ref already exists")
            self.tags[name] = data["sha"]
            return data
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
            if len(self.draft["assets"]) != len(self.files) + 1 or data["draft"]:
                raise AssertionError("Incomplete release")
            self.draft.update(data)
        else:
            raise AssertionError((method, path))
        return self.draft


class VersionPolicyTest(unittest.TestCase):
    def setUp(self):
        self.api = FakeGitHub()

    def merge(self, requested="1.2.0"):
        self.api.master = COMMIT
        self.api.dev = "d" * 40
        return r.tag_master(self.api, COMMIT, PREVIOUS, requested)

    def test_master_default_minor_and_idempotent_retry(self):
        self.assertEqual(self.merge(), "v1.3.0")
        self.assertEqual(self.merge(), "v1.3.0")
        self.assertEqual(self.api.writes, [("POST", "git/refs")])
        self.assertEqual(self.api.tags["v1.3.0"], COMMIT)
        self.assertEqual(self.api.tags["v1.2.0"], PREVIOUS)

    def test_legacy_published_master_baseline_and_stale_pubspec(self):
        self.api = FakeGitHub(base="v0.9.7")
        self.api.published.append({"tag_name": "v0.9.7", "draft": False, "prerelease": False})
        r.check_tag(self.api, "v0.9.8", COMMIT)
        self.assertEqual(self.merge("0.9.7"), "v0.10.0")
        self.assertEqual(r.master_candidate(self.api, self.api.tags, COMMIT, "0.9.7"), "v0.11.0")

    def test_explicit_major_and_larger_minor(self):
        self.assertEqual(self.merge("2.0.0"), "v2.0.0")
        self.api = FakeGitHub()
        self.assertEqual(self.merge("1.5.0"), "v1.5.0")

    def test_master_prerelease_is_not_a_second_stable_tag(self):
        self.assertEqual(self.merge(), "v1.3.0")
        r.check_tag(self.api, "v1.3.0-rc.1", COMMIT)
        with self.assertRaisesRegex(ValueError, "another stable version"):
            r.check_tag(self.api, "v1.4.0", COMMIT)

    def test_only_a_verified_patch_may_survive_a_dev_fast_forward(self):
        self.api.dev = "d" * 40
        self.api.dev_base = COMMIT
        with self.assertRaisesRegex(ValueError, "current dev/master"):
            r.check_tag(self.api, "v1.2.3", COMMIT)
        r.check_tag(self.api, "v1.2.3", COMMIT, allow_dev_advance=True)
        with self.assertRaisesRegex(ValueError, "current master"):
            r.check_tag(self.api, "v1.3.0", COMMIT, allow_dev_advance=True)
        self.api.commit = self.api.dev
        with self.assertRaisesRegex(ValueError, "tested commit"):
            r.check_tag(self.api, "v1.2.3", COMMIT, allow_dev_advance=True)
        self.api.dev_base = PREVIOUS
        with self.assertRaisesRegex(ValueError, "no longer part"):
            r.check_tag(self.api, "v1.2.3", COMMIT, allow_dev_advance=True)

    def test_master_rejects_wrong_tip_parent_or_conflicting_tags(self):
        with self.assertRaises(ValueError):
            r.tag_master(self.api, COMMIT, PREVIOUS, "1.3.0")
        for parents in [[], ["b" * 40], [PREVIOUS, "b" * 40]]:
            self.api.parents = parents
            with self.assertRaises(ValueError):
                self.merge()
        self.api.parents = [PREVIOUS]
        for tag, sha in [("v1.3.0", "b" * 40), ("1.3.0", COMMIT), ("v1.4.0", COMMIT)]:
            self.api.tags[tag] = sha
            with self.assertRaises(ValueError):
                self.merge()
            self.assertEqual(self.api.tags.pop(tag), sha)
        self.assertFalse(self.api.writes)

    def test_untagged_or_prerelease_master_cannot_start_a_new_line(self):
        for tag in ("v1.2.1", "v1.2.0-rc.1", "unrelated"):
            self.api = FakeGitHub(base=tag)
            with self.assertRaises(ValueError):
                self.merge()
            self.assertFalse(self.api.writes)

    def test_master_merge_cannot_request_a_patch_or_prerelease(self):
        for tag in ["1.3.1", "2.0.1", "2.1.0", "2.0.0-rc.1"]:
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                self.merge(tag)
        self.assertFalse(self.api.writes)

    def test_master_refuses_patch_and_non_advancing_series(self):
        self.api.master = COMMIT
        self.api.dev = "d" * 40
        for tag in ["v1.2.1", "1.2.1-rc.1", "1.1.0", "v1.2.0", "0.99.0"]:
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                r.check_tag(self.api, tag, COMMIT)
        r.check_tag(self.api, "v1.3.0", COMMIT)
        r.check_tag(self.api, "2.0.0", COMMIT)

    def test_optional_dev_tags_must_advance_the_existing_line(self):
        self.api.tags["v1.2.4"] = "f" * 40
        for tag in ("v1.2.5", "1.2.7", "1.2.5-rc.1"):
            r.check_tag(self.api, tag, COMMIT)
        for tag in ("v1.2.3", "v1.2.4", "1.2.4-rc.1", "1.3.0", "v1.3.1", "1.1.9", "v2.0.1"):
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                r.check_tag(self.api, tag, COMMIT)
        self.api.tags["1.2.5"] = COMMIT
        with self.assertRaisesRegex(ValueError, "already tagged"):
            r.check_tag(self.api, "v1.2.5", COMMIT)
        self.assertFalse(self.api.writes)

    def test_older_tag_pages_are_read_and_unrelated_names_ignored(self):
        self.api.tags = {f"build-{i}": COMMIT for i in range(100)}
        self.api.tags["1.9.0"] = PREVIOUS
        self.assertEqual(self.merge("1.9.7"), "v1.10.0")

    def test_only_push_of_the_matching_tag_or_master_can_publish(self):
        with patch.object(os, "environ", {"GITHUB_EVENT_NAME": "push"}):
            r.check_push("refs/heads/master", "v1.3.0")
            r.check_push("refs/tags/v1.2.1", "v1.2.1")
            for ref, tag in [("refs/heads/master", "v1.2.1"),
                             ("refs/heads/master", "v1.3.0-rc.1"),
                             ("refs/heads/dev/master", "v1.2.1"),
                             ("refs/tags/v1.2.2", "v1.2.1")]:
                with self.assertRaises(ValueError):
                    r.check_push(ref, tag)
        with patch.object(os, "environ", {"GITHUB_EVENT_NAME": "workflow_dispatch"}):
            with self.assertRaises(ValueError):
                r.check_push("refs/heads/master", "v1.3.0")

    def test_notes_prefer_current_version_then_short_unreleased_summary(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "CHANGELOG.md").write_text(
                "# 更新记录\n## 未发布\n- A\n- B\n- C\n- D\n## 1.2.4\n- 已发布\n", "utf8")
            self.assertEqual(r.release_notes("v1.2.4", root), "- 已发布")
            self.assertEqual(r.release_notes("1.3.0", root), "- A\n- B\n- C")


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

    def test_master_merge_publishes_exactly_one_minor_release(self):
        self.api.master = COMMIT
        self.api.dev = "d" * 40
        r.stage(self.artifacts, self.output)
        for _ in range(2):
            tag = r.tag_master(self.api, COMMIT, PREVIOUS, "1.2.9")
            r.publish(tag, COMMIT, self.output, self.api, signed=True,
                      windows_sha256=r.sha(self.output / r.PLAYER),
                      checksums_sha256=r.sha(self.output / r.CHECKSUMS))
        self.assertEqual(self.api.draft["tag_name"], "v1.3.0")
        self.assertFalse(self.api.draft["draft"])
        self.assertEqual(self.api.writes.count(("POST", "git/refs")), 1)
        self.assertEqual(self.api.writes.count(("POST", "releases")), 1)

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

    def test_patch_outside_dev_master_cannot_create_a_draft(self):
        r.stage(self.artifacts, self.output)
        self.api.dev = "b" * 40
        with self.assertRaisesRegex(ValueError, "dev/master"):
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

    def test_release_body_only_contains_the_summary_and_retry_marker(self):
        r.stage(self.artifacts, self.output)
        r.publish("v1.2.3", COMMIT, self.output, self.api, signed=True, windows_sha256=r.sha(self.output / r.PLAYER))
        self.assertEqual(self.api.draft["body"], r.release_notes("1.2.3") + f"\n\n<!-- cineisle-release:{COMMIT} -->")
        self.assertFalse(self.api.draft["generate_release_notes"])
        self.assertNotIn("安装与更新", self.api.draft["body"])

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
        with patch.object(os, "environ", dict(os.environ, CINEISLE_WINDOWS_RSA_MODULUS=pin,
                                              CINEISLE_WINDOWS_KEY_BASE64=base64.b64encode(key).decode())):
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
        with patch.object(os, "environ", dict(os.environ, CINEISLE_WINDOWS_RSA_MODULUS="")):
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
