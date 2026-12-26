#!/usr/bin/env python3
"""Build an isolated pinned immutable fuse2fs candidate; no install or mount."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import uuid

REPO = Path(__file__).resolve().parents[3]
LOCAL = REPO / ".local/LinuxProviders"
COMMIT = "7ee1d505ef3b37831215f490411f346fe57e9053"
ARCHIVE_HASH = "b29a35af359c2e1122cb298206cb64673e222a2028d1087a9b02fd4df04e4786"
FUSE_HASH = "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655"

def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()

def main():
    if os.getuid() == 0 or os.getuid() != os.geteuid():
        raise RuntimeError("ordinary user only")
    archive = LOCAL / ("e2fsprogs-" + COMMIT + ".tar.gz")
    fuse = REPO / ".local/NTFS/protected-payload-local7/lib/libfuse.2.dylib"
    if sha(archive) != ARCHIVE_HASH or sha(fuse) != FUSE_HASH:
        raise RuntimeError("pinned source or reviewed FUSE2 library changed")
    root = LOCAL / ("ext-mount-build-" + str(uuid.uuid4()))
    root.mkdir(mode=0o700)
    print(str(root), flush=True)
    previous = None
    selector_path = LOCAL / "current-ext-mount-build.json"
    if selector_path.exists():
        selected = json.loads(selector_path.read_text())
        previous = LOCAL / selected["buildDirectory"]
        if sha(previous / "build-record.json") != selected["buildRecordSHA256"]:
            raise RuntimeError("previous build record changed")
        old = json.loads((previous / "build-record.json").read_text())
        if old["archiveSHA256"] != ARCHIVE_HASH:
            raise RuntimeError("previous build source changed")
        for path, expected in old["artifacts"].items():
            if sha(previous / path) != expected:
                raise RuntimeError("previous tool changed")
    with tarfile.open(archive) as contents:
        members = contents.getmembers()
        if previous:
            members = [m for m in members if m.isfile() and
                       (m.name.endswith(".h") or m.name.endswith("/misc/fuse2fs.c") or
                        "COPYING" in m.name or "NOTICE" in m.name)]
        contents.extractall(root, members=members, filter="data")
    source = root / ("e2fsprogs-" + COMMIT)
    original = (source / "misc/fuse2fs.c").read_text()
    text = original
    start = text.index("int main(int argc, char *argv[])")
    end = text.index("\nstatic int __translate_error(", start)
    text = text[:start] + '#include "terndrive-adapter.h"\n' + text[end:]
    text = text.replace("\tcase EUCLEAN:\n", "#if EUCLEAN != EIO\n\tcase EUCLEAN:\n#endif\n")
    text = text.replace(".setxattr = op_setxattr,", ".setxattr = NULL,")
    text = text.replace(".getxattr = op_getxattr,", ".getxattr = NULL,")
    assert text.count("statbuf->st_uid = inode_uid(inode);") == 1
    assert text.count("statbuf->st_gid = inode_gid(inode);") == 1
    text = text.replace("statbuf->st_uid = inode_uid(inode);", "statbuf->st_uid = getuid(); /* private mount owner view */")
    text = text.replace("statbuf->st_gid = inode_gid(inode);", "statbuf->st_gid = getgid(); /* private mount owner view */")
    assert text.count("return got ? (int) got : ret;") == 2
    text = text.replace("return got ? (int) got : ret;", "return ret ? ret : (int) got;")
    # RO errors are reported, never persisted or cleared on source media.
    start = text.index("\t/* Make a note in the error log */")
    end = text.index("\n\treturn ret;", start)
    text = text[:start] + '\t(void)is_err; (void)now; (void)ino; (void)file; (void)line; (void)ff;\n' + text[end:]
    (source / "misc/fuse2fs.c").write_text(text)
    adapter = Path(__file__).with_name("adapter.h")
    shutil.copyfile(adapter, source / "misc/terndrive-adapter.h")
    build = root / "objects"
    build.mkdir()
    env = {"PATH": "/usr/bin:/bin", "CC": "/usr/bin/clang", "CFLAGS": "-O2", "LC_ALL": "C"}
    commands = [["../" + source.name + "/configure", "--disable-nls", "--disable-elf-shlibs",
                 "--disable-fsck", "--disable-fuse2fs", "--prefix=/unused-terndrive-research-prefix"],
                ["/usr/bin/make", "MAKE=/usr/bin/make", "-j8"]]
    reused = {}
    if previous:
        files = list((previous / "objects/lib").rglob("*.h")) + [previous / "objects/lib/config.h"]
        files += [previous / ("objects/lib/" + name) for name in
                  ("libext2fs.a", "libe2p.a", "libcom_err.a", "libuuid.a")]
        files += [previous / p for p in old["artifacts"]]
        for path in dict.fromkeys(files):
            if not path.exists(): continue
            rel = path.relative_to(previous / "objects")
            target = build / rel; target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, target)
            shutil.copymode(path, target)
            reused[str(rel)] = sha(path)
        commands = []
    else:
        for name, command in zip(("configure.log", "libraries.log"), commands):
            with (root / name).open("w") as log:
                subprocess.run(command, cwd=build, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    (root / "bin").mkdir(); (root / "lib").mkdir()
    shutil.copyfile(fuse, root / "lib/libfuse.2.dylib")
    (root / "resources").mkdir()
    for name in ("EXT2.icns", "EXT3.icns", "EXT4.icns"):
        shutil.copyfile(REPO / "LocalSetup/FilesystemIcons/Linux" / name, root / "resources" / name)
        (root / "resources" / name).chmod(0o644)
    compiler = ["/usr/bin/clang", "-O2", "-g", "-DFUSE_USE_VERSION=29", "-DFUSE_DARWIN_ENABLE_EXTENSIONS=0",
                "-I" + str(build / "lib"), "-I" + str(build), "-I" + str(source / "lib"),
                "-I/usr/local/include/fuse", str(source / "misc/fuse2fs.c"),
                "-o", str(root / "bin/terndrive-ext-ro"), str(build / "lib/libext2fs.a"),
                str(build / "lib/libe2p.a"), str(build / "lib/libcom_err.a"),
                str(build / "lib/libuuid.a"), str(root / "lib/libfuse.2.dylib"),
                "-Wl,-rpath,@executable_path/../lib"]
    with (root / "worker-build.log").open("w") as log:
        subprocess.run(compiler, cwd=build, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    record = {"sourceCommit": COMMIT, "archiveSHA256": ARCHIVE_HASH,
              "adapterSHA256": sha(adapter), "patchedSourceSHA256": sha(source / "misc/fuse2fs.c"),
              "buildScriptSHA256": sha(Path(__file__)), "commands": commands + [compiler],
              "fuseHeaders": {str(p): sha(p) for p in sorted(Path("/usr/local/include/fuse").glob("*.h"))},
              "reusedLibrariesFrom": str(previous) if previous else None,
              "reusedInputs": reused,
              "workerSHA256": sha(root / "bin/terndrive-ext-ro"), "libfuseSHA256": FUSE_HASH,
              "iconSHA256": {name: sha(root / "resources" / name) for name in ("EXT2.icns", "EXT3.icns", "EXT4.icns")},
              "artifacts": {p: sha(root / p) for p in ["objects/misc/mke2fs", "objects/debugfs/debugfs", "objects/misc/mke2fs.conf"]},
              "sourceScope": "readonly-file-or-block-fd3", "installed": False}
    (root / "build-record.json").write_text(json.dumps(record, indent=2) + "\n")
    selector = {"buildDirectory": root.name, "buildRecordSHA256": sha(root / "build-record.json")}
    (LOCAL / "current-ext-mount-build.json").write_text(json.dumps(selector, indent=2) + "\n")
    print(json.dumps(record, indent=2))

if __name__ == "__main__":
    main()
