#!/usr/bin/env python3
"""Run TernDrive's offline Linux fixtures with disposable SwiftPM and home directories."""

import argparse
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SHELL_ENTRIES = [
    "Install-TernDrive.command", "scripts/install-local.sh", "scripts/build-pkg.sh",
    "scripts/package-release.sh", "scripts/publish-update.sh",
]


def swift_result(report, name):
    # SwiftPM may create separate XCTest and Swift Testing documents. The
    # portable suites all use Swift Testing. Never count an empty XCTest run.
    path = report / f"{name}-swift-testing.xml"
    if not path.exists():
        path = report / f"{name}.xml"
    root = ET.parse(path).getroot()
    suites = list(root.iter("testsuite"))
    totals = {key: sum(int(s.get(key, "0")) for s in suites)
              for key in ("tests", "errors", "failures", "skipped")}
    cases = list(root.iter("testcase"))
    if not cases or totals["tests"] != len(cases) or any(totals[key] for key in ("errors", "failures", "skipped")):
        raise ValueError(f"{path.name} has missing, failed or skipped cases: {totals}")
    by_target = {}
    for case in cases:
        target = case.get("classname", "").split(".")[0]
        by_target[target] = by_target.get(target, 0) + 1
    return {"passed": len(cases), "skipped": 0, "targets": by_target}


def python_result(log):
    count = re.search(r"^Ran (\d+) tests? in ", log, re.MULTILINE)
    outcome = re.search(r"^OK(?: \(skipped=(\d+)\))?$", log, re.MULTILINE)
    if not count or not outcome or not int(count[1]):
        raise ValueError("Expected a successful, nonempty unittest run")
    skipped = int(outcome[1] or 0)
    return {"passed": int(count[1]) - skipped, "skipped": skipped}


def run_all(work, report, jobs):
    # Allowlist the environment. Do not inherit live device proof flags, test
    # filters, signing variables, shell startup hooks or package settings.
    env = {"PATH": os.environ["PATH"], "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8"}
    for key, name in [("HOME", "home"), ("TMPDIR", "tmp"), ("XDG_CACHE_HOME", "cache"),
                      ("CLANG_MODULE_CACHE_PATH", "modules")]:
        path = work / name
        path.mkdir()
        env[key] = str(path)
    env["SWIFTPM_MODULECACHE_OVERRIDE"] = env["CLANG_MODULE_CACHE_PATH"]
    results = {}

    def run(name, command):
        print(f"Running {name}", flush=True)
        log = report / f"{name}.log"
        with log.open("x", encoding="utf-8") as stream:
            print("$", shlex.join(command), file=stream, flush=True)
            outcome = subprocess.run(command, cwd=ROOT, env=env, stdin=subprocess.DEVNULL,
                                     stdout=stream, stderr=subprocess.STDOUT)
        output = log.read_text(encoding="utf-8", errors="replace")
        if outcome.returncode:
            print(output[-3000:], file=sys.stderr)
            raise RuntimeError(f"{name} exited with {outcome.returncode}")
        return output

    run("swift-version", ["swift", "--version"])
    for entry in SHELL_ENTRIES:
        run(f"syntax-{Path(entry).stem}", ["/bin/bash", "-n", entry])
    for name, arguments in [("setup-help", ["--help"]), ("setup-plan", ["--dry-run"]),
                            ("discovery-plan", ["--ad-hoc", "--dry-run"])]:
        output = run(name, ["./Install-TernDrive.command", *arguments])
        if "--dry-run" in arguments and "[Dry-Run]" not in output:
            raise ValueError(f"{name} did not confirm dry run")

    python = [sys.executable, "-IB"]
    for name, folder, pattern in [("release", "Tests/Release", "test_*.py"),
                                  ("packaging", "LocalSetup/Installer/Tests", "test_packaging.py")]:
        output = run(name, [*python, "-m", "unittest", "discover", "-v", "-s", folder, "-p", pattern])
        results[name] = python_result(output)
        # Only the CryptoKit signature fixture is expected to skip on Linux.
        allowed = 1 if name == "release" and "skipped 'CryptoKit needs a Mac'" in output else 0
        if results[name]["skipped"] != allowed:
            raise ValueError(f"Unexpected skip in {name}")

    for name, package in [("core", "Packages/MacNTFSCore"), ("installer", "LocalSetup/Installer"),
                          ("app-models", None)]:
        options = ["--jobs", str(jobs), "--xunit-output", str(report / f"{name}.xml")]
        if package is None:
            command = [*python, "scripts/test_app_models.py", *options]
        else:
            scratch = work / name
            command = ["swift", "test", "--package-path", package, "--disable-automatic-resolution",
                       "--scratch-path", str(scratch / "swift"), "--cache-path", str(scratch / "cache"),
                       "--config-path", str(scratch / "config"), "--security-path", str(scratch / "security"),
                       "-Xswiftc", "-strict-concurrency=complete", "-Xswiftc", "-warnings-as-errors", *options]
        run(name, command)
        results[name] = swift_result(report, name)

    totals = {key: sum(result[key] for result in results.values()) for key in ("passed", "skipped")}
    summary = {"platform": sys.platform, "suites": results, "total": totals}
    (report / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    for name, result in results.items():
        print(f"{name}  {result['passed']} passed, {result['skipped']} skipped")
    print(f"Total  {totals['passed']} passed, {totals['skipped']} skipped")
    print("These are Linux fixtures only. Run scripts/release_preflight.py separately to check release metadata.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--report-dir", type=Path, help="Keep logs and test XML in a new directory")
    args = parser.parse_args()
    if sys.platform != "linux":
        parser.error("On macOS use the full package and Xcode checks. This subset is Linux-only.")
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="terndrive-fixtures-") as root:
        work = Path(root)
        report = args.report_dir.absolute() if args.report_dir else work / "reports"
        report.mkdir(parents=True, exist_ok=False)
        if args.report_dir:
            print(f"Reports  {report}")
        run_all(work, report, args.jobs)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, ET.ParseError) as error:
        sys.exit(str(error))
