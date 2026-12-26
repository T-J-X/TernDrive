#!/usr/bin/env python3
"""Build a fixed ordinary-user PhotoRec image-carving worker. Never installs or invokes it."""
from pathlib import Path
import hashlib
import json
import os
import shutil
import subprocess
import tarfile
import urllib.request
import uuid

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SOURCE_SHA256 = "f8343be20cb4001c5d91a2e3bcd918398f00ae6d8310894a5a9f2feb813c283f"

def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError("Pinned source anchor changed: " + old[:80])
    return text.replace(old, new)

def patch(source):
    # The stop flag is shared with a POSIX signal handler, including upstream scan units.
    for filename in ("phmain.c", "testdisk.c", "phbf.c", "phcli.c", "phbs.c", "ppartseln.c", "phrecn.c", "fat_unformat.c", "psearchn.c"):
        unit = source / "src" / filename
        text = unit.read_text()
        if filename in ("phmain.c", "testdisk.c"):
            text = replace_once(text, "int need_to_stop=0;", "volatile sig_atomic_t need_to_stop=0;")
        else:
            text = replace_once(text, "extern int need_to_stop;", "extern volatile sig_atomic_t need_to_stop;")
        unit.write_text(text)
    main = source / "src/phmain.c"
    text = main.read_text()
    text = replace_once(text, "int main( int argc, char **argv )", "int td_photorec_main( int argc, char **argv )")
    start = text.index("static void sighup_hdlr(int sig)\n{")
    end = text.index("\n}\n#endif", start) + 2
    text = text[:start] + "static void sighup_hdlr(int sig)\n{\n  (void)sig; need_to_stop=1;\n}" + text[end:]
    text = replace_once(text, "  if(list_disk==NULL)\n    list_disk=hd_parse(list_disk, options.verbose, testdisk_mode);", "  if(list_disk==NULL) return 78;")
    text = replace_once(text, "  file_options_load(options.list_file_format);", "  /* Fixed defaults: never load user configuration. */")
    main.write_text(text + '\n#include "terndrive_recovery_entry.h"\n')
    disk = source / "src/hdaccess.c"
    text = disk.read_text()
    anchor = text.index("disk_t *file_test_availability(const char *device, const int verbose, int testdisk_mode)")
    start = text.index("  int try_readonly=1;", anchor)
    end = text.index("  if(hd_h<0)\n  {\n    if(verbose>1)", start)
    text = text[:start] + '''  if(strcmp(device, "/dev/fd/3") != 0 || (fcntl(3, F_GETFL) & O_ACCMODE) != O_RDONLY) return NULL;
  mode=O_RDONLY;
  testdisk_mode=TESTDISK_O_RDONLY|TESTDISK_O_READAHEAD_32K;
  hd_h=dup(3);
''' + text[end:]
    text = replace_once(text, "  return align_pread(&file_pread_aux, disk_car, buf, count, offset);", "  /* Flat regular-image reads have no raw-device alignment or reopen semantics. */\n  return td_image_pread(buf, count, offset);")
    anchor = "static int file_nopwrite(disk_t *disk_car, const void *buf, const unsigned int count, const uint64_t offset)\n{"
    text = replace_once(text, anchor, anchor + "\n  td_refused_source_write();")
    anchor = "static int file_pwrite(disk_t *disk_car, const void *buf, const unsigned int count, const uint64_t offset)\n{"
    text = replace_once(text, anchor, anchor + "\n  td_refused_source_write(); errno=EROFS; return -1;")
    disk.write_text(text)
    recovery = source / "src/phrecn.c"
    text = recovery.read_text()
    anchor = "  free(params->file_stats);\n  params->file_stats=NULL;"
    text = replace_once(text, anchor, "  td_scan_finished(ind_stop==PSTATUS_OK, params->file_nbr);\n" + anchor)
    recovery.write_text(text)
    for name in ("terndrive_recovery_entry.h", "terndrive_recovery_contract.h"):
        shutil.copyfile(HERE / name, source / "src" / name)

def main():
    if os.getuid() == 0 or os.getuid() != os.geteuid():
        raise SystemExit("Build as the ordinary user.")
    base = ROOT / ".local/RecoveryProviders"
    base.mkdir(parents=True, exist_ok=True)
    archive = base / "testdisk-7.2.tar.bz2"
    if not archive.exists():
        with urllib.request.urlopen("https://www.cgsecurity.org/testdisk-7.2.tar.bz2", timeout=60) as remote:
            data = remote.read(16 * 1024 * 1024 + 1)
        if len(data) > 16 * 1024 * 1024: raise ValueError("Source exceeds bounded download size")
        archive.write_bytes(data)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != SOURCE_SHA256:
        raise ValueError("PhotoRec source digest mismatch")
    output = base / ("photorec-build-" + str(uuid.uuid4()))
    output.mkdir()
    with tarfile.open(archive) as tar:
        tar.extractall(output, filter="data")
    source = output / "testdisk-7.2"
    patch(source)
    environment = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(Path.home()), "LC_ALL": "C", "CC": "/usr/bin/clang", "CFLAGS": "-O2 -g -mmacosx-version-min=27.0"}
    configure = ["./configure", "--without-ncurses", "--without-ext2fs", "--without-ntfs", "--without-ntfs3g", "--without-ewf", "--without-reiserfs", "--without-jpeg", "--without-iconv", "--without-uuid", "--enable-missing-uuid-ok", "--disable-sudo", "--disable-dfxml"]
    with (output / "build.log").open("w") as log:
        subprocess.run(configure, cwd=source, env=environment, stdout=log, stderr=subprocess.STDOUT, check=True)
        subprocess.run(["/usr/bin/make", "-C", "src", "-j4", "photorec", "CPPFLAGS=-I. -include terndrive_recovery_contract.h"], cwd=source, env=environment, stdout=log, stderr=subprocess.STDOUT, check=True)
    binary = output / "bin/terndrive-photorec"
    binary.parent.mkdir(); shutil.copyfile(source / "src/photorec", binary); binary.chmod(0o755)
    dependencies = subprocess.check_output(["/usr/bin/otool", "-L", str(binary)], text=True)
    if any(not line.strip().startswith(("/usr/lib/", "/System/Library/")) for line in dependencies.splitlines()[1:]):
        raise ValueError("Worker has a non-system runtime dependency")
    manifest = {"sourceSHA256": SOURCE_SHA256, "binary": str(binary), "binarySHA256": hashlib.sha256(binary.read_bytes()).hexdigest(),
                "sourceMode": "regular-image-fd3-readonly", "destinationMode": "retained-fd4-other-native-filesystem", "installed": False,
                "adapterSHA256": {name: hashlib.sha256((HERE / name).read_bytes()).hexdigest() for name in ("terndrive_recovery_entry.h", "terndrive_recovery_contract.h", "build_provider.py")}, "dependencies": dependencies}
    (output / "build.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(json.dumps(manifest, indent=2))

if __name__ == "__main__":
    main()
