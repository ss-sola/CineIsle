"""Optionally sign the two release APKs using a repository-specific keystore."""
import base64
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


def configuration(env):
    keys = ("KEYSTORE_BASE64", "KEY_ALIAS", "STORE_PASSWORD", "KEY_PASSWORD")
    store, alias, password, key_password = (env.get(PREFIX + k, "") for k in keys)
    if not any((store, alias, password, key_password)):
        return None
    if not all((store, alias, password)):
        raise ValueError("Incomplete Android signing configuration. No release uploaded.")
    return base64.b64decode("".join(store.split()), validate=True), alias, password, key_password or password


def run_tool(command, env):
    # Do not include tool arguments, keystore details or subprocess output in logs.
    result = subprocess.run(command, env=env, stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError("Android signing or verification failed. Check the SDK and secrets.")
    return result.stdout


def sign(directory, env):
    release.verify(directory, release.FILES)
    config = configuration(env)
    if config is None:
        print("No fixed signing key configured. Keeping development signatures.")
        return False
    store, alias, password, key_password = config
    base = Path(env["ANDROID_HOME"]) / "build-tools"
    tools = max((p for p in base.iterdir() if re.fullmatch(r"\d+\.\d+\.\d+", p.name)),
                key=lambda p: tuple(map(int, p.name.split("."))))
    signer = ["java", "-jar", str(tools / "lib/apksigner.jar")]
    align = str(tools / ("zipalign.exe" if os.name == "nt" else "zipalign"))
    child = {key: value for key, value in env.items() if not key.startswith(PREFIX)}
    certificates = set()
    with tempfile.TemporaryDirectory(dir=env.get("RUNNER_TEMP")) as tmp:
        keystore = Path(tmp) / "signing.keystore"
        keystore.write_bytes(store)
        keystore.chmod(0o600)
        for name in release.APKS.values():
            destination = Path(tmp) / name
            run_tool([*signer, "sign", "--ks", str(keystore), "--ks-key-alias", alias,
                      "--ks-pass", "env:STORE_PASS", "--key-pass", "env:KEY_PASS",
                      "--v4-signing-enabled", "false", "--out", str(destination),
                      str(directory / name)], dict(child, STORE_PASS=password, KEY_PASS=key_password))
            report = run_tool([*signer, "verify", "--print-certs", str(destination)], child)
            matches = re.findall(rb"Signer #\d+ certificate SHA-256 digest: ([a-fA-F0-9]{64})", report)
            if len(matches) != 1:
                raise ValueError("Expected a single signing certificate")
            certificates.add(matches[0])
            run_tool([align, "-c", "-P", "16", "4", str(destination)], child)
        if len(certificates) != 1:
            raise ValueError("APK signatures do not match")
        for name in release.APKS.values():
            shutil.copyfile(Path(tmp) / name, directory / name)
    release.write_checksums(directory)
    print("Both APKs signed and verified with the configured certificate.")
    return True


if __name__ == "__main__":
    signed = sign(Path("release"), os.environ)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as output:
        print(f"signed={str(signed).lower()}", file=output)
