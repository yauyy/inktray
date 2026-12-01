#!/usr/bin/env python3
"""Persistent local development signing. Never changes system certificate trust."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import secrets
import shlex
import subprocess
import sys
import tempfile

RELEASE_IDENTIFIER = "app.inktray.desktop"
DEVELOPMENT_IDENTIFIER = "app.inktray.desktop.development"
NAME = "Inktray Local Development"
ROOT = Path(os.environ.get("INKTRAY_SIGNING_DIR", "~/Library/Application Support/Inktray/CodeSigning")).expanduser()


def run(args, input_data=None):
    result = subprocess.run(args, input=input_data, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode:
        # Never include argv: keychain/import arguments can contain credentials.
        detail = result.stderr.decode(errors="replace").strip()[-1600:]
        raise RuntimeError(f"{Path(args[0]).name} failed ({result.returncode}): {detail}")
    return result.stdout


def prepare(allow_create=False):
    if not ROOT.is_dir() and not allow_create:
        raise RuntimeError("固定签名身份目录缺失。请恢复原目录；首次设置请显式运行 local_signing.py setup。")
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    ROOT.chmod(0o700)
    metadata = ROOT / "identity.json"
    keychain = ROOT / "inktray-signing.keychain-db"
    password_file = ROOT / "keychain-password"
    certificate = ROOT / "certificate.cer"
    if metadata.exists():
        config = json.loads(metadata.read_text())
        if not all(p.is_file() for p in [keychain, password_file, certificate]):
            raise RuntimeError("固定签名身份文件缺失。请恢复原 CodeSigning 目录；不会重新生成身份或回退临时签名。")
        if hashlib.sha1(certificate.read_bytes()).hexdigest().upper() != config["sha1"]:
            raise RuntimeError("固定签名证书与记录不一致，已停止构建。")
        return config, keychain, password_file
    if not allow_create:
        raise RuntimeError("固定签名身份尚未初始化。首次设置请运行 local_signing.py setup；已有身份丢失请恢复原目录。")
    if keychain.exists() or password_file.exists() or certificate.exists():
        raise RuntimeError("本地签名设置未完整完成。保留现有文件供修复，禁止静默更换签名身份。")

    password = secrets.token_urlsafe(48)
    descriptor = os.open(password_file, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(descriptor, "w") as output:
        output.write(password)
    # The dedicated keychain is explicitly selected for signing. It must not
    # become the user's default or remain in their general search list.
    previous = shlex.split(run(["/usr/bin/security", "list-keychains", "-d", "user"]).decode())
    run(["/usr/bin/security", "create-keychain", "-p", password, str(keychain)])
    current = shlex.split(run(["/usr/bin/security", "list-keychains", "-d", "user"]).decode())
    if str(keychain) not in previous and str(keychain) in current:
        run(["/usr/bin/security", "list-keychains", "-d", "user", "-s", *[p for p in current if p != str(keychain)]])
    run(["/usr/bin/security", "set-keychain-settings", "-lut", "21600", str(keychain)])
    run(["/usr/bin/security", "unlock-keychain", "-p", password, str(keychain)])
    with tempfile.TemporaryDirectory(prefix=".identity-", dir=ROOT) as temp:
        work = Path(temp)
        key, pem, p12 = work / "private.pem", work / "certificate.pem", work / "identity.p12"
        config_path = work / "openssl.cnf"
        config_path.write_text("""[req]
prompt = no
distinguished_name = subject
x509_extensions = signing
[subject]
CN = Inktray Local Development
O = Inktray Local Development
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = codeSigning
subjectKeyIdentifier = hash
""")
        run(["/usr/bin/openssl", "req", "-new", "-x509", "-newkey", "rsa:3072", "-nodes", "-sha256", "-days", "3650", "-config", str(config_path), "-keyout", str(key), "-out", str(pem)])
        key.chmod(0o600)
        run(["/usr/bin/openssl", "x509", "-in", str(pem), "-outform", "DER", "-out", str(certificate)])
        run(["/usr/bin/openssl", "pkcs12", "-export", "-inkey", str(key), "-in", str(pem), "-name", NAME, "-out", str(p12), "-passout", "stdin"], (password + "\n").encode())
        p12.chmod(0o600)
        run(["/usr/bin/security", "import", str(p12), "-k", str(keychain), "-f", "pkcs12", "-P", password, "-x", "-T", "/usr/bin/codesign"])
        run(["/usr/bin/security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", password, str(keychain)])
    config = {"name": NAME, "identifier": RELEASE_IDENTIFIER, "sha1": hashlib.sha1(certificate.read_bytes()).hexdigest().upper(), "trustSettingsChanged": False}
    metadata.write_text(json.dumps(config, indent=2) + "\n")
    metadata.chmod(0o600)
    return config, keychain, password_file


def main():
    setup = sys.argv[1:] == ["setup"]
    if not setup and (len(sys.argv) != 3 or sys.argv[1] != "sign"):
        raise RuntimeError("Usage: local_signing.py setup | sign /absolute/path/Inktray.app")
    if not setup:
        bundle = Path(sys.argv[2]).resolve()
        with (bundle / "Contents/Info.plist").open("rb") as stream:
            identifier = plistlib.load(stream).get("CFBundleIdentifier")
        if identifier not in (RELEASE_IDENTIFIER, DEVELOPMENT_IDENTIFIER):
            raise RuntimeError(f"该签名工具仅用于 {RELEASE_IDENTIFIER} 和 {DEVELOPMENT_IDENTIFIER}。")
        if not ROOT.is_dir():
            raise RuntimeError("固定签名身份目录缺失，构建已停止；请恢复原目录，不会自动生成新身份。")
    else:
        ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (ROOT / ".lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        keychain = ROOT / "inktray-signing.keychain-db"
        try:
            config, keychain, password_file = prepare(allow_create=setup)
            if setup:
                print(f"Stable local identity ready: {config['sha1']}")
                return
            password = password_file.read_text()
            run(["/usr/bin/security", "unlock-keychain", "-p", password, str(keychain)])
            requirement = f'identifier "{identifier}" and certificate leaf = H"{config["sha1"]}"'
            run(["/usr/bin/codesign", "--force", "--sign", config["sha1"], "--keychain", str(keychain), "--identifier", identifier, "--timestamp=none", "--requirements", "=designated => " + requirement, str(bundle)])
            run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R=" + requirement, str(bundle)])
            print(f"Stable local signature verified: {config['sha1']}")
        finally:
            if keychain.is_file():
                run(["/usr/bin/security", "lock-keychain", str(keychain)])


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main()
    except Exception as error:
        print(f"Local signing failed: {error}", file=sys.stderr)
        sys.exit(1)
