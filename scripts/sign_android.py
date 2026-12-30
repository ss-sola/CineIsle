"""Sign the Android release APKs. The original debug key stays off CI."""
import base64
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

if __package__:
    from . import release
else:
    import release

PREFIX = "CINEISLE_ANDROID_"
# Public fingerprints only. Rotation requires reviewed changes to these pins.
PREVIOUS = "9a7400d571e56c706050f14ee22cbec91bbbcd13cc6f133606aa46154054424a"
CURRENT = "baca5ec942b15cf4cec30baa292ad75a7c7e4409af111bf5f752853b67ea0e38"
LINEAGE = "cfb6b13c9a8a42360e923083ec355bcf118ab80ca352caaa15310c68f037e66f"


def configuration(env):
    names = ("KEYSTORE_BASE64", "KEY_ALIAS", "STORE_PASSWORD", "KEY_PASSWORD", "LINEAGE_BASE64")
    values = [env.get(PREFIX + name, "") for name in names]
    if not all(values):
        raise ValueError("Incomplete release signing configuration. No release uploaded.")
    store, alias, password, key_password, lineage = values
    history = base64.b64decode("".join(lineage.split()), validate=True)
    if hashlib.sha256(history).hexdigest() != LINEAGE:
        raise ValueError("Unexpected Android signing lineage")
    return base64.b64decode("".join(store.split()), validate=True), alias, password, key_password, history


def run_tool(command, env):
    # Never log signer arguments, credentials or raw output.
    result = subprocess.run(command, env=env, stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=180)
    if result.returncode:
        raise RuntimeError("Android signing or verification failed. Check the SDK and secrets.")
    return result.stdout.decode("utf-8", errors="replace")


def certificates(report):
    # Fingerprint the actual DER certificates; apksigner changes its display
    # labels between versions and can include SDK information in the names.
    pems = re.findall(r"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----",
                      report, flags=re.DOTALL)
    return [hashlib.sha256(base64.b64decode("".join(pem.split()), validate=True)).hexdigest()
            for pem in pems]


def verify_report(report, legacy, history=None):
    certs = certificates(report)
    if certs != [CURRENT]:
        raise ValueError(f"Unexpected APK signer. Received {len(certs)} certificate(s): {certs}")
    scheme = 2 if legacy else 3
    if not re.search(rf"Verified using v{scheme} scheme .*: true", report):
        raise ValueError(f"Missing APK v{scheme} signature")
    if not legacy:
        chain = certificates(history or "")
        old = (history or "").partition("Signer #2")[0]
        if chain != [PREVIOUS, CURRENT]:
            raise ValueError("Missing proof of rotation from the published 0.9.2 signer")
        # AndroidX defines a signature-protected receiver permission. Removing
        # this grant prevents Android from upgrading the original installation.
        for key, value in (("installed data", "true"), ("permission", "true"),
                           ("shared UID", "false"), ("rollback", "false"), ("auth", "false")):
            if not re.search(rf"Has {key} capability\s*:\s*{value}\b", old):
                raise ValueError(f"Unexpected rotation capability: {key}")


def sign(directory, env):
    release.verify(directory, release.FILES)
    store, alias, password, key_password, history = configuration(env)
    base = Path(env["ANDROID_HOME"]) / "build-tools"
    tools = base / "36.0.0"
    if not (tools / "lib/apksigner.jar").is_file():
        raise RuntimeError("Android SDK Build Tools 36.0.0 required for signing")
    signer = ["java", "-Duser.language=en", "-jar", str(tools / "lib/apksigner.jar")]
    ext = ".exe" if os.name == "nt" else ""
    child = {k: v for k, v in env.items() if not k.startswith(PREFIX)}
    with tempfile.TemporaryDirectory(dir=env.get("RUNNER_TEMP")) as tmp:
        keystore = Path(tmp) / "signing.p12"
        keystore.write_bytes(store)
        if os.name != "nt":
            keystore.chmod(0o600)
        lineage = Path(tmp) / "signing.lineage"
        lineage.write_bytes(history)
        for name in release.APKS.values():
            legacy = "-7-8-" in name
            abi = next(abi for abi in release.ABIS if name.endswith(f"-{abi}.apk"))
            level = 24 if legacy else 28
            apk = directory / name
            info = run_tool([str(tools / ("aapt" + ext)), "dump", "badging", str(apk)], child)
            match = re.search(r"^package: name='org\.cineisle\.player' versionCode='(\d+)'", info)
            if (not match or int(match[1]) <= 4014 or f"sdkVersion:'{level}'" not in info
                    or f"native-code: '{abi}'" not in info
                    or f"versionName='{release.version(env['RELEASE_TAG'])}'" not in info):
                raise ValueError(f"Unexpected package, ABI, version code or minimum SDK in {name}")
            destination = Path(tmp) / name
            # v2 cannot carry a signing history. The v3-only package declares
            # API 28 as its actual minimum. No old private key is needed here.
            options = (["--v2-signing-enabled", "true"] if legacy else
                       ["--v2-signing-enabled", "false", "--rotation-min-sdk-version", "28",
                        "--lineage", str(lineage)])
            run_tool([*signer, "sign", "--ks", str(keystore), "--ks-key-alias", alias,
                      "--ks-pass", "env:STORE_PASS", "--key-pass", "env:KEY_PASS",
                      "--v1-signing-enabled", "false", "--v3-signing-enabled", "true",
                      "--v4-signing-enabled", "false", *options, "--out", str(destination),
                      str(apk)], dict(child, STORE_PASS=password, KEY_PASS=key_password))
            report = run_tool([*signer, "verify", "--verbose", "--print-certs-pem", str(destination)], child)
            embedded = None if legacy else run_tool(
                [*signer, "lineage", "--in", str(destination), "--print-certs-pem"], child)
            verify_report(report, legacy, embedded)
            run_tool([*signer, "verify", "--min-sdk-version", str(level),
                      "--max-sdk-version", str(level), str(destination)], child)
            run_tool([str(tools / ("zipalign" + ext)), "-c", "-P", "16", "4", str(destination)], child)
            print(f"Verified {name}, API {level}+, versionCode {match[1]}, rotation={not legacy}")
        for name in release.APKS.values():
            shutil.copyfile(Path(tmp) / name, directory / name)
    release.write_checksums(directory)
    print(f"All APKs signed by SHA-256 {CURRENT}")
    return True


if __name__ == "__main__":
    sign(Path("release"), os.environ)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as output:
        print("signed=true", file=output)
