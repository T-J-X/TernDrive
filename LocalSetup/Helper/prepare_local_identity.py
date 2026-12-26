#!/usr/bin/env python3
"""Create a personal signing identity with native password UI and no trust-root changes.

The persistent key stays in a dedicated keychain. Only certificate hashes, paths, and
build configuration are written to the repository's ignored .local directory.
"""
import json
import os
from pathlib import Path
import secrets
import shlex
import subprocess
import tempfile


def run(stage, arguments, timeout=300):
    print(stage, flush=True)
    result = subprocess.run(arguments, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f"{stage}: exit {result.returncode}: {result.stderr.strip()[:1200]}")
    return result


def main():
    if os.geteuid() == 0:
        raise RuntimeError("Run as the signed-in user; this script does not install a helper.")
    repository = Path(__file__).resolve().parents[2]
    output = repository / ".local" / "helper-signing"
    output.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(output, 0o700)
    keychain = Path.home() / "Library" / "Keychains" / "MacNTFS-Personal.keychain-db"
    metadata = output / "identity.json"
    if keychain.exists():
        raise RuntimeError("The personal keychain already exists. Preserve it; unlock it with security unlock-keychain -u and use the recorded identity. This script never replaces signing keys.")
    original = shlex.split(run("Read user keychain search list", ["/usr/bin/security", "list-keychains", "-d", "user"]).stdout)
    created = False
    try:
        with tempfile.TemporaryDirectory(prefix="macntfs-personal-identity-") as temporary:
            directory = Path(temporary)
            os.chmod(directory, 0o700)
            configuration = directory / "certificate.cnf"
            configuration.write_text("""[req]
distinguished_name=dn
x509_extensions=extensions
prompt=no
[dn]
CN=Mac NTFS Personal Code Signing
[extensions]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
""")
            private_key = directory / "private.pem"
            certificate = directory / "certificate.pem"
            run("Generate the dedicated personal signing key", ["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:3072", "-nodes",
                "-keyout", str(private_key), "-out", str(certificate), "-days", "3650", "-config", str(configuration)])
            os.chmod(private_key, 0o600)
            fingerprint = run("Read public certificate fingerprint", ["/usr/bin/openssl", "x509", "-in", str(certificate), "-noout", "-fingerprint", "-sha1"]).stdout.strip().split("=", 1)[1].replace(":", "")
            # -P means a native SecurityAgent password dialog; no password enters Python or argv.
            run("Choose a password in the macOS dialog for the dedicated Mac NTFS keychain", ["/usr/bin/security", "create-keychain", "-P", str(keychain)])
            created = True
            run("Import the public certificate into its dedicated keychain", ["/usr/bin/security", "import", str(certificate), "-k", str(keychain)])
            run("Import the non-exportable private key, scoped to codesign", ["/usr/bin/security", "import", str(private_key), "-k", str(keychain), "-x", "-T", "/usr/bin/codesign"])
            source = directory / "identity-check.c"
            binary = directory / "identity-check"
            source.write_text("int main(void) { return 0; }\n")
            run("Compile a disposable identity check", ["/usr/bin/xcrun", "clang", str(source), "-o", str(binary)])
            run("Authorize codesign in any macOS keychain dialog", ["/usr/bin/codesign", "--force", "--keychain", str(keychain), "--sign", fingerprint,
                "--identifier", "personal.macntfs.identity-check", str(binary)])
            requirement = f'identifier "personal.macntfs.identity-check" and certificate leaf = H"{fingerprint}"'
            run("Verify the exact personal certificate", ["/usr/bin/codesign", "--verify", "--strict", "-R=" + requirement, str(binary)])
            configuration_path = output / "LocalSigning.xcconfig"
            configuration_path.write_text(f'''// Public identity facts only. Private key remains in the dedicated keychain.
CODE_SIGN_STYLE = Manual
CODE_SIGN_IDENTITY = {fingerprint}
OTHER_CODE_SIGN_FLAGS = --keychain "{keychain}"
MACNTFS_CLIENT_REQUIREMENT = identifier "personal.macntfs.app" and certificate leaf = H"{fingerprint}"
MACNTFS_HELPER_REQUIREMENT = identifier "personal.macntfs.helper" and certificate leaf = H"{fingerprint}"
''')
            metadata.write_text(json.dumps({"certificate_sha1": fingerprint, "keychain": str(keychain),
                "xcconfig": str(configuration_path), "trust_settings_changed": False,
                "installed_helper_qualified": False}, indent=2) + "\n")
            print(f"Public signing configuration: {configuration_path}", flush=True)
            print("Keep the keychain and remember its password. No root helper was installed or registered.", flush=True)
    finally:
        run("Restore the original user keychain search list", ["/usr/bin/security", "list-keychains", "-d", "user", "-s", *original])
        if created and not metadata.exists():
            print(f"Setup is incomplete. The new keychain is preserved for diagnosis: {keychain}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except subprocess.TimeoutExpired:
        raise SystemExit("A macOS approval or setup command timed out. No password was collected by this script.")
    except Exception as error:
        raise SystemExit(str(error))
