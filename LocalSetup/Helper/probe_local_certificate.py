#!/usr/bin/env python3
"""Contained local-certificate code-signing probe; never installs a helper or adds trust roots."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import secrets
import shlex
import shutil
import subprocess
import tempfile
import uuid


def run(stage, arguments, *, expected=(0,), timeout=30):
    result = subprocess.run(arguments, text=True, capture_output=True, timeout=timeout)
    if result.returncode not in expected:
        # Do not include argv: keychain and PKCS#12 passwords are command arguments.
        raise RuntimeError(f"{stage}: exit {result.returncode}: {result.stderr.strip()[:1000]}")
    return result


def main():
    if os.geteuid() == 0:
        raise RuntimeError("This ordinary-user signing probe refuses root.")
    repository = Path(__file__).resolve().parents[2]
    evidence_directory = repository / ".local" / "helper-certificate-probe"
    evidence_directory.mkdir(parents=True, exist_ok=True)
    original_search = shlex.split(run("read keychain search list", ["/usr/bin/security", "list-keychains", "-d", "user"]).stdout)
    evidence = {"scope": "ordinary-user temporary-keychain code signing only", "trust_settings_changed": False,
                "root_helper_installed": False, "cases": [], "status": "BLOCKED"}
    with tempfile.TemporaryDirectory(prefix="macntfs-certificate-probe-") as temporary:
        directory = Path(temporary)
        os.chmod(directory, 0o700)
        keychain = directory / "probe.keychain-db"
        keychain_password = secrets.token_urlsafe(32)
        bundle_password = secrets.token_urlsafe(32)
        created = False
        try:
            configuration = directory / "certificate.cnf"
            configuration.write_text("""[req]
distinguished_name=dn
x509_extensions=extensions
prompt=no
[dn]
CN=Mac NTFS Disposable Signing Probe
[extensions]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
""")
            key = directory / "key.pem"
            certificate = directory / "certificate.pem"
            bundle = directory / "identity.p12"
            run("generate disposable certificate", ["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", str(key), "-out", str(certificate), "-days", "1", "-config", str(configuration)])
            os.chmod(key, 0o600)
            run("export disposable identity", ["/usr/bin/openssl", "pkcs12", "-export", "-inkey", str(key), "-in", str(certificate),
                "-out", str(bundle), "-passout", "pass:" + bundle_password])
            os.chmod(bundle, 0o600)
            fingerprint = run("certificate fingerprint", ["/usr/bin/openssl", "x509", "-in", str(certificate), "-noout", "-fingerprint", "-sha1"]).stdout.strip().split("=", 1)[1].replace(":", "")
            evidence["certificate_sha1"] = fingerprint
            run("create temporary keychain", ["/usr/bin/security", "create-keychain", "-p", keychain_password, str(keychain)])
            created = True
            run("unlock temporary keychain", ["/usr/bin/security", "unlock-keychain", "-p", keychain_password, str(keychain)])
            run("import temporary identity", ["/usr/bin/security", "import", str(bundle), "-k", str(keychain), "-P", bundle_password,
                "-T", "/usr/bin/codesign"])
            run("scope temporary private-key access", ["/usr/bin/security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:",
                "-s", "-k", keychain_password, str(keychain)])
            source = directory / "probe.c"
            executable = directory / "probe"
            source.write_text("int main(void) { return 0; }\n")
            run("compile no-op probe", ["/usr/bin/xcrun", "clang", str(source), "-o", str(executable)])
            run("sign with temporary local certificate", ["/usr/bin/codesign", "--force", "--keychain", str(keychain), "--sign", fingerprint,
                "--identifier", "personal.macntfs.localprobe", str(executable)])
            requirement = f'identifier "personal.macntfs.localprobe" and certificate leaf = H"{fingerprint}"'
            exact = run("verify exact local certificate", ["/usr/bin/codesign", "--verify", "--strict", "-R=" + requirement, str(executable)])
            evidence["cases"].append({"case": "exact certificate and identifier", "exit": exact.returncode})
            wrong = run("reject different local certificate", ["/usr/bin/codesign", "--verify",
                '-R=identifier "personal.macntfs.localprobe" and certificate leaf = H"' + "0" * 40 + '"', str(executable)], expected=(1, 3))
            evidence["cases"].append({"case": "wrong certificate", "exit": wrong.returncode})
            before = hashlib.sha256(executable.read_bytes()).hexdigest()
            source.write_text("int main(void) { return 1; }\n")
            run("recompile changed no-op probe", ["/usr/bin/xcrun", "clang", str(source), "-o", str(executable)])
            run("sign changed code with same certificate", ["/usr/bin/codesign", "--force", "--keychain", str(keychain), "--sign", fingerprint,
                "--identifier", "personal.macntfs.localprobe", str(executable)])
            run("verify stable identity across rebuild", ["/usr/bin/codesign", "--verify", "--strict", "-R=" + requirement, str(executable)])
            evidence["cases"].append({"case": "same certificate after code changes", "exit": 0,
                                      "binary_changed": before != hashlib.sha256(executable.read_bytes()).hexdigest()})
            probe_source = repository / "Tests" / "SigningProbe" / "PeerProbe.m"
            probe = directory / "xpc-probe"
            run("compile no-op XPC peers", ["/usr/bin/xcrun", "clang", "-fobjc-arc", "-framework", "Foundation",
                                           str(probe_source), "-o", str(probe)])
            peers = {}
            for name, identifier in [("server", "personal.macntfs.helper"), ("client", "personal.macntfs.app"),
                                     ("wrong-client", "personal.macntfs.other"), ("same-id-adhoc", "personal.macntfs.app"),
                                     ("changed-client", "personal.macntfs.app")]:
                path = directory / name
                shutil.copy2(probe, path)
                if name == "changed-client":
                    path.write_bytes(path.read_bytes().replace(b"authenticated reply", b"authenticated other"))
                signing = ["--sign", "-"] if name == "same-id-adhoc" else ["--keychain", str(keychain), "--sign", fingerprint]
                run("sign no-op XPC peer", ["/usr/bin/codesign", "--force", *signing, "--identifier", identifier, str(path)])
                peers[name] = path
            client_requirement = f'identifier "personal.macntfs.app" and certificate leaf = H"{fingerprint}"'
            helper_requirement = f'identifier "personal.macntfs.helper" and certificate leaf = H"{fingerprint}"'
            wrong_helper_requirement = 'identifier "personal.macntfs.helper" and certificate leaf = H"' + "0" * 40 + '"'
            service = "local.macntfs.certificate-probe." + uuid.uuid4().hex
            plist = directory / "service.plist"
            plist.write_bytes(plistlib.dumps({"Label": service, "ProgramArguments": [str(peers["server"]), "server", service, client_requirement],
                "MachServices": {service: True}, "RunAtLoad": True}))
            domain = f"gui/{os.getuid()}"
            run("start contained user XPC service", ["/bin/launchctl", "bootstrap", domain, str(plist)])
            try:
                for name, client, requirement, expected in [
                    ("XPC exact certificate peers", "client", helper_requirement, 0),
                    ("XPC wrong client identifier", "wrong-client", helper_requirement, 2),
                    ("XPC same client identifier ad-hoc signed", "same-id-adhoc", helper_requirement, 2),
                    ("XPC wrong helper certificate", "client", wrong_helper_requirement, 2),
                    ("XPC changed client signed with same certificate", "changed-client", helper_requirement, 0),
                ]:
                    result = run(name, [str(peers[client]), "client", service, requirement], expected=(expected,))
                    evidence["cases"].append({"case": name, "exit": result.returncode})
            finally:
                run("remove contained user XPC service", ["/bin/launchctl", "bootout", f"{domain}/{service}"])
            evidence["xpc_source_sha256"] = hashlib.sha256(probe_source.read_bytes()).hexdigest()
            evidence["status"] = "PASS_SUBSET"
        except subprocess.TimeoutExpired:
            evidence["failure"] = "A contained probe command timed out. Command arguments are redacted."
        except Exception as error:
            evidence["failure"] = str(error)
        finally:
            # Restore the exact original user list even if create-keychain changed it implicitly.
            run("restore keychain search list", ["/usr/bin/security", "list-keychains", "-d", "user", "-s", *original_search])
            if created:
                run("delete temporary keychain", ["/usr/bin/security", "delete-keychain", str(keychain)])
            restored = shlex.split(run("verify restored search list", ["/usr/bin/security", "list-keychains", "-d", "user"]).stdout)
            evidence["search_list_restored"] = restored == original_search
            if restored != original_search:
                evidence["status"] = "FAIL_CLEANUP"
    output = evidence_directory / "latest.json"
    output.write_text(json.dumps(evidence, indent=2) + "\n")
    print(json.dumps(evidence, indent=2))
    return 0 if evidence["status"] == "PASS_SUBSET" else 1


if __name__ == "__main__":
    raise SystemExit(main())
