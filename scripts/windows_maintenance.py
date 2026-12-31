"""Create the portable inventory on Windows. Only the protected signing job sees a private key."""
import base64
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
HELPER = 'CineIsleMaintenance.exe'
INVENTORY = 'maintenance.txt'
SIGNATURE = 'maintenance.sig'
PREFIX = 'CineIsle/'


def pin():
    value = os.getenv('CINEISLE_WINDOWS_RSA_MODULUS', '').strip().upper()
    if value and not re.fullmatch('[A-F0-9]{768}', value):
        raise ValueError('Expected the hex modulus of the RSA-3072 public key')
    return value


def entry(name, data):
    if any(c in name for c in '\r\n\t\\:') or name.startswith('/') or '..' in name.split('/'):
        raise ValueError('Unsafe runtime name')
    return f'{hashlib.sha256(data).hexdigest()}\t{len(data)}\t{name}\n'.encode()


def inventory(archive, version, modulus):
    files = [n for n in archive.namelist() if n not in (PREFIX+'plugins/', PREFIX+'download/')]
    if len({n.casefold() for n in files}) != len(files):
        raise ValueError('Duplicate runtime entry')
    data = [f'CineIsle-x64\t{version}\t{modulus}\n'.encode()]
    for name in files:
        if name in (PREFIX+INVENTORY, PREFIX+SIGNATURE):
            continue
        if not name.startswith(PREFIX) or name.lower().startswith(('cineisle/plugins/', 'cineisle/download/')):
            raise ValueError('User data in runtime')
        data.append(entry(name[len(PREFIX):], archive.read(name)))
    return b''.join(data)


def add_helper(archive, version):
    modulus = pin()
    body = inventory(archive, version, modulus)
    # Embed the exact payload fingerprint as well as the publisher key. Local
    # unsigned builds can remove their own files but cannot install updates.
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        config = folder / 'Build.cs'
        config.write_text('static class Build { internal static readonly string Modulus = "' + modulus +
                          '"; internal static readonly string Inventory = "' + hashlib.sha256(body).hexdigest() + '"; }')
        compiler = Path(os.environ['SystemRoot']) / 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
        subprocess.run([str(compiler), '/nologo', '/target:winexe', '/platform:x64', '/optimize+', '/codepage:65001',
                        '/reference:System.IO.Compression.dll', '/reference:System.Windows.Forms.dll',
                        '/out:' + str(folder / HELPER), str(config),
                        str(ROOT / 'apps/player/windows/maintenance/Maintenance.cs')], check=True)
        binary = (folder / HELPER).read_bytes()
    archive.writestr(PREFIX + HELPER, binary)
    archive.writestr(PREFIX + INVENTORY, body + entry(HELPER, binary))


def sign(package, version):
    modulus = pin()
    if not modulus:
        raise ValueError('Missing Windows public key pin')
    secret = base64.b64decode(os.environ['CINEISLE_WINDOWS_KEY_BASE64'], validate=True)
    env = os.environ.copy()
    env.pop('CINEISLE_WINDOWS_KEY_BASE64', None)
    with zipfile.ZipFile(package, 'a') as archive, tempfile.TemporaryDirectory() as tmp:
        names = archive.namelist()
        if PREFIX + SIGNATURE in names or PREFIX + HELPER not in names:
            raise ValueError('Unexpected maintenance payload')
        body = inventory(archive, version, modulus)
        if body != archive.read(PREFIX + INVENTORY):
            raise ValueError('Package version, publisher pin or inventory mismatch')
        folder = Path(tmp)
        key, public, signature = folder / 'key', folder / 'public', folder / 'signature'
        key.touch(mode=0o600)
        key.write_bytes(secret)

        def openssl(*args, data=None):
            return subprocess.run(['openssl', *args], input=data, stdout=subprocess.PIPE, env=env, check=True).stdout

        actual = openssl('rsa', '-in', str(key), '-modulus', '-noout').decode().strip()
        if actual != 'Modulus=' + modulus:
            raise ValueError('Wrong Windows signing key')
        openssl('rsa', '-in', str(key), '-pubout', '-out', str(public))
        if b'Exponent: 65537 ' not in openssl('rsa', '-pubin', '-in', str(public), '-text', '-noout'):
            raise ValueError('Expected RSA public exponent 65537')
        openssl('dgst', '-sha256', '-sign', str(key), '-out', str(signature), data=body)
        openssl('dgst', '-sha256', '-verify', str(public), '-signature', str(signature), data=body)
        archive.writestr(PREFIX + SIGNATURE, signature.read_bytes())
