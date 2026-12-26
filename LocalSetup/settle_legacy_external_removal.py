#!/usr/bin/env python3
"""One reviewed post-reboot journal settlement. Default: print a plan, perform no action.

Python always runs as the ordinary user. Explicit inspection/settlement invokes only
fixed Apple system tools through the native administrator dialog. No disk tool runs.
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import shlex
import sqlite3
import subprocess
import tempfile
import stat
import uuid

ROOT = Path(__file__).resolve().parent.parent
JOURNAL = "/Library/Application Support/MacNTFS/Journal/operations.sqlite"
RECEIPT = "/Library/Application Support/MacNTFS/Journal/legacy-external-removal-B401AB1A.sqlite"
FIXTURE = "/Library/Application Support/TernDrive/Qualification/94AFE0B7-1C71-4D3E-960E-9E26DD0DBBCA/owned.dmg"
HELPER = "/Library/Application Support/TernDrive/TernDrive.app/Contents/Library/HelperTools/MacNTFSHelper"
HELPER_HASH = "d08955f046f9af7b122b77b03d58871f00243afb9480e181d9b50f845df3093c"
BOOT_UUID = "A5CAFD30-C52C-48BF-B47B-E11CEDB6FEEC"
OPERATION = "B401AB1A-2FC7-4C2E-8BD2-A2E58934F1A8"
REQUEST = "84674755-42E0-4356-82B3-22E2ED520448"
DIGEST = "abe1a7fd167353d36e3560832eb03fdc59eb6cddcd8c461e9965afcbcc3dc97c"
BEFORE_SHA256 = "c3b5fce71c06663eeb66266198559f76fb0cfaf206bfb9df85381c1da79f0e25"
# Frozen original raw record from the dated review; runtime never trusts that workspace file.
# --inspect must independently confirm exact byte equality before service maintenance.
BEFORE = b'{"workerMayExist":true,"canonicalDigest":"abe1a7fd167353d36e3560832eb03fdc59eb6cddcd8c461e9965afcbcc3dc97c","plan":{"helperEpoch":"8E008ACE-2815-44CA-9EBC-5AB645BD8C2B","draft":{"scope":"wholeDisk","scheme":"gpt","target":{"generation":25,"registryEntryID":4294971072,"bsdName":"disk6","helperEpoch":"8E008ACE-2815-44CA-9EBC-5AB645BD8C2B","attachmentID":"F16074F0-C159-496E-81BB-2277B3A701FB"},"label":"LEXAR MEDIA","filesystem":"ntfs"},"affectedIdentities":[{"generation":27,"helperEpoch":"8E008ACE-2815-44CA-9EBC-5AB645BD8C2B","registryEntryID":4294971080,"attachmentID":"A0DC94F3-1EBF-45EA-9B83-2E61F7140E26","bsdName":"disk6s2"},{"generation":25,"helperEpoch":"8E008ACE-2815-44CA-9EBC-5AB645BD8C2B","registryEntryID":4294971072,"attachmentID":"F16074F0-C159-496E-81BB-2277B3A701FB","bsdName":"disk6"},{"generation":26,"helperEpoch":"8E008ACE-2815-44CA-9EBC-5AB645BD8C2B","registryEntryID":4294971079,"attachmentID":"FB34CA47-C374-45CB-87DA-593E61BBEB2A","bsdName":"disk6s1"}],"id":"C738B9C2-B502-44CD-AB3C-CE2C48B8E22A","providerBuild":{"identifier":"ntfs-3g-fresh-gpt","version":"2026.9.18-local2-helper-gpt","digest":"f36f15783445623a0f506f777bd745f3b69cbc057b58daef0cc278218dc83e79"},"requestID":"CBC6C866-E16F-42C6-93EE-C607D8627651","clientSessionID":"62CFF49E-C8E0-44C3-9007-25888A4F1FEB","createdAt":812153165.321416,"expiresAt":812153285.321416,"digest":"d335db234d8d5bf28ac42365e89f9065b6f3968b994cd57e2dca63563ae75947","topologyRevision":45,"wholeDiskLayout":{"scheme":"gpt","geometry":{"physicalSectorSize":512,"sizeBytes":124623257600,"logicalSectorSize":512},"partitions":[{"startBytes":1048576,"lengthBytes":124621160448,"typeIdentifier":"EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"}]}},"mutationMayHaveBegun":true,"events":[{"sequence":1,"phase":"accepted","date":812153197.457418},{"sequence":2,"phase":"unmounting","date":812153208.536332},{"sequence":3,"phase":"readyToMutate","date":812153219.920751},{"sequence":4,"phase":"mutating","date":812153219.928353},{"sequence":5,"phase":"verifying","date":812153242.516502},{"sequence":6,"phase":"succeeded","date":812153242.642328},{"sequence":7,"phase":"mountingWritable","date":812153243.449165},{"sequence":8,"phase":"mountedWritable","date":812153243.888412},{"sequence":9,"phase":"unmountingOwned","date":812154731.588211},{"sequence":10,"phase":"outcomeUnknown","date":812154731.598653}],"principal":{"userID":501,"auditSessionID":100022},"operationID":"B401AB1A-2FC7-4C2E-8BD2-A2E58934F1A8","requestID":"84674755-42E0-4356-82B3-22E2ED520448","mount":{"mountPath":"\\/Volumes\\/TernDrive\\/355ea36e0c944bffade8665113f671f5","ownerUserID":501,"filesystemID":"905969687:30","accessMode":"readWrite","mountID":"8AE1FDBE-225E-43C3-ABB5-88A035C7B331","generation":1,"disk":{"helperEpoch":"8E008ACE-2815-44CA-9EBC-5AB645BD8C2B","generation":42,"attachmentID":"AC348590-6321-4D51-9F81-F38F9E3D8DA6","bsdName":"disk6s1","registryEntryID":4295016444}},"phase":"outcomeUnknown"}'
READ_SQL = "SELECT (SELECT count(*) FROM operations) AS record_count, id, principal, request_id, digest, hex(record) AS record_hex FROM operations LIMIT 2;"


def sql_text(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def apple_string(value: str) -> str:
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n') + '"'


def native(command: str) -> str:
    script = "do shell script " + apple_string(command) + " with administrator privileges"
    return subprocess.check_output(["/usr/bin/osascript", "-e", script], text=True)


def system(args: list[str]) -> str:
    return subprocess.check_output(args, text=True, env={"LANG": "C", "LC_ALL": "C"})


def verify_row(rows: list[dict]) -> bytes:
    if len(rows) != 1:
        raise ValueError("Expected exactly one journal record")
    row = rows[0]
    expected = {"record_count": 1, "id": OPERATION, "principal": "501:100022", "request_id": REQUEST, "digest": DIGEST}
    if any(row.get(key) != value for key, value in expected.items()):
        raise ValueError("Journal identity/count changed; no recovery action allowed")
    blob = bytes.fromhex(row["record_hex"])
    if blob != BEFORE or hashlib.sha256(blob).hexdigest() != BEFORE_SHA256:
        raise ValueError("Raw journal bytes changed; preserve new evidence and review again")
    return blob


def protected_checks(paths: list[str]) -> str:
    # All paths are compile-time constants. ACLs and every ancestor are checked as root.
    all_paths = {"/"}
    for value in paths:
        path = Path(value)
        all_paths.add(str(path))
        all_paths.update(str(parent) for parent in path.parents)
    words = " ".join(shlex.quote(path) for path in sorted(all_paths, key=lambda p: (p.count('/'), p)))
    return f"""for p in {words}; do
    [ ! -L "$p" ] && [ -e "$p" ] || exit 31
    [ "$(/usr/bin/stat -f %u "$p")" = 0 ] || exit 32
    mode=$(/usr/bin/stat -f %Lp "$p")
    [ $((0$mode & 022)) -eq 0 ] || exit 33
    [ "$(/bin/ls -lde "$p" | /usr/bin/wc -l | /usr/bin/tr -d ' ')" = 1 ] || exit 34
done
"""


def root_prefix() -> str:
    return """set -eu
umask 077
export LC_ALL=C LANG=C
""" + protected_checks([JOURNAL, HELPER]) + f"""
[ "$(/usr/sbin/sysctl -n kern.bootsessionuuid)" = {shlex.quote(BOOT_UUID)} ] || exit 35
[ "$(/usr/sbin/sysctl -n kern.boottime | /usr/bin/cut -d '}}' -f 1)" = '{{ sec = 1790464165, usec = 490844 ' ] || exit 36
[ "$(/usr/bin/shasum -a 256 {shlex.quote(HELPER)} | /usr/bin/cut -d ' ' -f 1)" = {HELPER_HASH} ] || exit 37
[ "$(/usr/bin/stat -f '%l:%HT' {shlex.quote(JOURNAL)})" = '1:Regular File' ] || exit 38
"""


def absent_checks() -> str:
    return """if service=$(/bin/launchctl print system/personal.macntfs.helper 2>&1); then exit 40; fi
case "$service" in *'Could not find service "personal.macntfs.helper"'*) ;; *) exit 41;; esac
processes=$(/bin/ps -axo comm=)
if /usr/bin/printf '%s\\n' "$processes" | /usr/bin/grep -E '/(MacNTFSHelper|ntfs-3g|ntfs-worker-launcher|mount_macfuse|MFMount)$' >/dev/null; then exit 42; fi
mounts=$(/sbin/mount)
if /usr/bin/printf '%s\\n' "$mounts" | /usr/bin/grep -E '(TernDrive|355ea36e0c944bffade8665113f671f5|macfuse)' >/dev/null; then exit 43; fi
"""


def shell_command(script: str) -> str:
    # Root executes only protected OS binaries and these reviewed literal instructions.
    return "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " + shlex.quote(script)


def inspect() -> None:
    script = root_prefix() + "/usr/bin/sqlite3 -noinit -nofollow -readonly -json " + shlex.quote(JOURNAL) + " " + shlex.quote(READ_SQL)
    rows = json.loads(native(shell_command(script)))
    destination = ROOT / ".build/reboot-recovery/inspection.json"
    destination.parent.mkdir(parents=True, exist_ok=True)
    # Preserve the fresh read even if its bytes differ from the fixed candidate predicate.
    destination.write_text(json.dumps({"bootUUID": BOOT_UUID, "rows": rows,
                                      "status": "read-only root journal captured; validation pending"}, indent=2) + "\n")
    blob = verify_row(rows)
    fixture_script = "set -eu\n" + protected_checks([FIXTURE]) + "/usr/bin/stat -f '%u:%Lp:%i:%z:%l:%HT' " + shlex.quote(FIXTURE)
    fixture = native(shell_command(fixture_script)).strip()
    report = {"bootUUID": BOOT_UUID, "rows": rows, "recordSHA256": hashlib.sha256(blob).hexdigest(),
              "fixtureStat": fixture, "fixtureExpected": "0:600:128613731:536870912:1:Regular File",
              "imageAssociationsPlist": system(["/usr/bin/hdiutil", "info", "-plist"]),
              "launchctl": system(["/bin/launchctl", "print", "system/personal.macntfs.helper"]),
              "status": "read-only-inspection; journal and service unchanged"}
    destination.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({"report": str(destination), "recordSHA256": BEFORE_SHA256, "fixtureStat": fixture}, indent=2))


def predicate(prefix: str) -> str:
    blob = "X'" + BEFORE.hex() + "'"
    return f"""(SELECT count(*) FROM {prefix}.operations)=1 AND
(SELECT count(*) FROM {prefix}.operations WHERE id={sql_text(OPERATION)} AND principal='501:100022'
AND request_id={sql_text(REQUEST)} AND digest={sql_text(DIGEST)} AND typeof(record)='blob' AND record={blob})=1"""


def settlement_sql(journal: str = JOURNAL, report: bytes = b"fixture-only") -> str:
    # The receipt is the main database. First COMMIT is durable before any production write.
    return f"""PRAGMA trusted_schema=OFF;
PRAGMA synchronous=FULL;
PRAGMA fullfsync=ON;
ATTACH DATABASE {sql_text('file:' + journal + '?mode=ro')} AS original;
CREATE TEMP TABLE assertion(ok INTEGER NOT NULL CHECK(ok=1));
INSERT INTO assertion VALUES({predicate('original')});
BEGIN IMMEDIATE;
INSERT INTO assertion VALUES({predicate('original')});
CREATE TABLE before_operation(id TEXT, principal TEXT, request_id TEXT, digest TEXT, record BLOB);
INSERT INTO before_operation SELECT id,principal,request_id,digest,record FROM original.operations;
CREATE TABLE evidence(key TEXT PRIMARY KEY, value TEXT NOT NULL);
INSERT INTO evidence VALUES
('beforeSHA256',{sql_text(BEFORE_SHA256)}),('helperSHA256',{sql_text(HELPER_HASH)}),
('bootUUID',{sql_text(BOOT_UUID)}),('oldHelperEpoch','8E008ACE-2815-44CA-9EBC-5AB645BD8C2B'),
('oldProcess','59034 started 2026-09-26 23:03:51 BST; ended by verified later reboot'),
('unregistration','Operator invoked successful public SMAppService.unregister; root independently observed service absent before settlement'),
('resourceEvidence','Original workers and descriptors ended by reboot; current service, worker and TernDrive mount checks absent'),
('meaning','Externally removed; obsolete resources ended by reboot. No helper-confirmed clean eject or independently observed clean worker exit.'),
('unregistrationReportHex',{sql_text(report.hex())}),
('unregistrationReportSHA256',{sql_text(hashlib.sha256(report).hexdigest())}),
('reportTrust','User-context diagnostic is supporting evidence; root service/worker/mount checks independently govern settlement'),
('preparedAtUTC',strftime('%Y-%m-%dT%H:%M:%fZ','now'));
COMMIT;
DETACH DATABASE original;
ATTACH DATABASE {sql_text('file:' + journal + '?mode=rw')} AS production;
PRAGMA production.synchronous=FULL;
PRAGMA production.fullfsync=ON;
BEGIN IMMEDIATE;
INSERT INTO assertion VALUES({predicate('production')});
INSERT INTO assertion SELECT count(*)=1 FROM production.operations p JOIN before_operation b
ON p.id=b.id AND p.principal=b.principal AND p.request_id=b.request_id AND p.digest=b.digest AND p.record=b.record;
CREATE TABLE after_operation(id TEXT, principal TEXT, request_id TEXT, digest TEXT, record BLOB);
INSERT INTO after_operation SELECT id,principal,request_id,digest,
CAST(json_remove(json_set(json_insert(CAST(record AS TEXT),'$.events[#]',
json_object('sequence',11,'phase','externallyRemoved','date',unixepoch('now','subsec')-978307200.0)),
'$.phase','externallyRemoved','$.workerMayExist',json('false')),'$.mount') AS BLOB)
FROM before_operation;
UPDATE production.operations SET record=(SELECT record FROM after_operation) WHERE id={sql_text(OPERATION)};
INSERT INTO assertion VALUES(changes()=1);
INSERT INTO assertion SELECT record=(SELECT record FROM after_operation) FROM production.operations;
INSERT INTO evidence VALUES('committedAtUTC',strftime('%Y-%m-%dT%H:%M:%fZ','now'));
COMMIT;
DETACH DATABASE production;
ATTACH DATABASE {sql_text('file:' + journal + '?mode=ro')} AS reopened;
INSERT INTO assertion VALUES((SELECT count(*) FROM reopened.operations)=1);
INSERT INTO assertion SELECT p.id=b.id AND p.principal=b.principal AND p.request_id=b.request_id AND p.digest=b.digest
AND p.record=b.record FROM reopened.operations p, after_operation b;
SELECT json_object('before_hex',hex((SELECT record FROM before_operation)),
'after_hex',hex((SELECT record FROM after_operation)),'status','settled-and-reopened');
"""


def verify_after(blob: bytes) -> None:
    before = json.loads(BEFORE)
    after = json.loads(blob)
    new_event = after["events"][-1]
    if new_event["sequence"] != 11 or new_event["phase"] != "externallyRemoved" or not isinstance(new_event["date"], (int, float)):
        raise ValueError("Unexpected settlement event")
    before["events"].append(new_event)
    before["phase"] = "externallyRemoved"
    before["workerMayExist"] = False
    del before["mount"]
    if after != before:
        raise ValueError("Settlement changed unrelated history")


def sqlite_command(path: str, sql: str) -> str:
    # Apple's CLI can continue a multi-statement positional argument after a failure even
    # with -bail. Batch stdin stops at the first error, as the negative fixtures verify.
    delimiter = "TERNDRIVE_FIXED_SQL_END"
    if delimiter in sql:
        raise ValueError("Unexpected SQL delimiter")
    return "/usr/bin/sqlite3 -noinit -nofollow -batch -bail " + shlex.quote(path) + " <<'" + delimiter + "'\n" + sql + "\n" + delimiter + "\n"


def validate_unregistration_report(data: bytes, modified: float) -> None:
    report = json.loads(data)
    if (report.get("mode") != "--helper-recover-legacy-removal-smoke"
            or report.get("status") != "legacy-post-reboot-helper-registration-removed"
            or report.get("failure") is not None):
        raise ValueError("A successful current supported-unregistration diagnostic is required")
    uuid.UUID(report["invocationID"])
    observed = datetime.datetime.fromisoformat(report["observedAt"].replace("Z", "+00:00")).timestamp()
    now = datetime.datetime.now(datetime.timezone.utc).timestamp()
    if not 1790464165 <= observed <= modified <= now + 1:
        raise ValueError("Unregistration report predates this boot or has an invalid timestamp")


def unregistration_report() -> bytes:
    path = Path(tempfile.gettempdir()) / "TernDrive-helper-smoke.json"
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    try:
        metadata = os.fstat(fd)
        if (not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid()
                or metadata.st_nlink != 1 or not 0 < metadata.st_size <= 65536):
            raise ValueError("Unregistration diagnostic has unexpected file identity")
        data = os.read(fd, 65537)
        validate_unregistration_report(data, metadata.st_mtime)
        return data
    finally:
        os.close(fd)


def apply() -> None:
    # Explicit flag is the operator attestation of successful public unregistration.
    # Registration absence is independently enforced again inside the elevated script.
    report = unregistration_report()
    script = root_prefix() + absent_checks() + f"""
[ ! -e {shlex.quote(RECEIPT)} ] && [ ! -L {shlex.quote(RECEIPT)} ] || exit 44
set -C
: > {shlex.quote(RECEIPT)}
set +C
""" + sqlite_command(RECEIPT, settlement_sql(report=report))
    result = json.loads(native(shell_command(script)))
    before = bytes.fromhex(result["before_hex"])
    after = bytes.fromhex(result["after_hex"])
    if before != BEFORE:
        raise ValueError("Receipt differs; stop and preserve all evidence")
    verify_after(after)
    after_hash = hashlib.sha256(after).hexdigest()
    # Separate exact comparison on the reopened files before storing the SHA-256 receipt.
    final_sql = f"""PRAGMA synchronous=FULL; PRAGMA fullfsync=ON;
CREATE TEMP TABLE assertion(ok INTEGER NOT NULL CHECK(ok=1));
ATTACH DATABASE {sql_text('file:' + JOURNAL + '?mode=ro')} AS verified;
INSERT INTO assertion VALUES((SELECT count(*) FROM verified.operations)=1);
INSERT INTO assertion SELECT record=X'{after.hex()}' FROM verified.operations;
INSERT INTO assertion SELECT record=X'{after.hex()}' FROM after_operation;
BEGIN IMMEDIATE;
INSERT INTO evidence VALUES('afterSHA256',{sql_text(after_hash)});
COMMIT;
SELECT 'receipt-hashes-confirmed';"""
    final_script = root_prefix() + absent_checks() + protected_checks([RECEIPT]) + sqlite_command(RECEIPT, final_sql)
    confirmation = native(shell_command(final_script)).strip()
    print(json.dumps({"status": confirmation, "receipt": RECEIPT, "beforeSHA256": BEFORE_SHA256, "afterSHA256": after_hash}, indent=2))


# Protected system runtime used only by the separately invoked fixed image cleanup.
PERL_BASE = "/System/Library/Perl/5.34"
PERL_ARCH = PERL_BASE + "/darwin-thread-multi-2level"
PERL_RUNTIME = ["/usr/bin/perl", PERL_ARCH + "/CORE/libperl.dylib"] + [
    PERL_BASE + "/" + name for name in (
        "Carp.pm", "Exporter.pm", "Exporter/Heavy.pm", "JSON/PP.pm", "JSON/PP/Boolean.pm",
        "SelectSaver.pm", "Symbol.pm", "XSLoader.pm", "bytes.pm", "constant.pm", "overload.pm",
        "overloading.pm", "strict.pm", "warnings.pm", "warnings/register.pm")
] + [PERL_ARCH + "/" + name for name in (
    "Fcntl.pm", "IO.pm", "IO/Handle.pm", "List/Util.pm", "Scalar/Util.pm",
    "auto/Fcntl/Fcntl.bundle", "auto/List/Util/Util.bundle", "auto/IO/IO.bundle")]
CLEANUP_DIRECTORY = ".retired-94AFE0B7-A5CAFD30"


CLEANUP_FINAL_OBSERVATION = r'''
my ($service,$service_status)=capture('/bin/launchctl','print','system/personal.macntfs.helper');
$service_status!=0 && $service =~ /Could not find service "personal\.macntfs\.helper"/ or die "helper registration reappeared";
my $processes=successful_capture('/bin/ps','-axo','comm=');
$processes !~ m{/(?:MacNTFSHelper|ntfs-3g|ntfs-worker-launcher|mount_macfuse|MFMount)$}m or die "owned worker reappeared";
'''


def cleanup_program(parent: str, device: int, inode: int, size: int, owner: int = 0) -> str:
    # Inputs are fixed production constants, or generated disposable self-test identities.
    # No CLI argument supplies a path, inode, executable, module, or environment entry.
    literal_parent = "'" + parent.replace("\\", "\\\\").replace("'", "\\'") + "'"
    prelude = "my $parent=" + literal_parent + f"; my ($device,$inode,$size,$owner)=({device},{inode},{size},{owner});\n"
    return r'''
BEGIN { @INC=("/System/Library/Perl/5.34/darwin-thread-multi-2level","/System/Library/Perl/5.34"); }
use strict;
use warnings;
use Fcntl qw(:DEFAULT :mode F_SETFD FD_CLOEXEC);
use JSON::PP;
use IO::Handle;
''' + prelude + r'''
my $quarantine='.retired-94AFE0B7-A5CAFD30';
my $original='owned.dmg';
my $json=JSON::PP->new->canonical;
umask 0077;
sub capture {
    my (@args)=@_;
    my $pid=open(my $pipe,'-|');
    defined($pid) or die "observer fork: $!";
    if (!$pid) {
        open(STDERR,'>&STDOUT') or die "observer output: $!";
        exec {$args[0]} @args;
        die "observer exec: $!";
    }
    my $data='';
    while (1) {
        my $count=read($pipe,my $chunk,65536);
        defined($count) or die "observer read: $!";
        last if !$count;
        $data.=$chunk;
        length($data)<=1048576 or die "observer output limit";
    }
    close($pipe);
    return ($data,$?);
}
sub successful_capture {
    my ($output,$status)=capture(@_);
    $status==0 or die "observer failed: $output";
    return $output;
}
sub durable_file {
    my ($path,$data)=@_;
    sysopen(my $output,$path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600) or die "evidence create: $!";
    print {$output} $data or die "evidence write: $!";
    $output->flush() && $output->sync() or die "evidence synchronize: $!";
    close($output) or die "evidence close: $!";
}
sub media_observation {
    my ($stem)=@_;
    my $plist=successful_capture('/usr/bin/hdiutil','info','-plist');
    durable_file("$quarantine/$stem.plist",$plist);
    my $images=$json->decode(successful_capture('/usr/bin/plutil','-extract','images','json','-o','-',"$quarantine/$stem.plist"));
    ref($images) eq 'ARRAY' or die "unknown image association schema";
    for my $image (@$images) {
        ref($image) eq 'HASH' && defined($image->{'image-path'}) && !ref($image->{'image-path'})
            or die "image association lacks path";
        # This recovery permits only the observed system simulator/toolchain image classes.
        # An attachment by another name or /dev/fd capability therefore also refuses.
        $image->{'image-path'} =~ m{\A/System/Library/AssetsV2/com_apple_MobileAsset_(?:iOSSimulatorRuntime|MetalToolchain)/}
            or die "non-system image still attached";
        $json->encode($image) !~ /TernDrive|94AFE0B7|owned\.dmg/i or die "fixture still associated";
    }
    my $mounts=successful_capture('/sbin/mount');
    $mounts !~ /TernDrive|94AFE0B7|owned\.dmg|macfuse/i or die "owned mount remains";
    durable_file("$quarantine/$stem-mounts.txt",$mounts);
}
sub identity {
    my (@s)=@_;
    @s && S_ISREG($s[2]) && ($s[2]&07777)==0600 && $s[0]==$device && $s[1]==$inode
        && $s[3]==1 && $s[4]==$owner && $s[7]==$size or die "fixture identity changed";
}
sysopen(my $directory,$parent,O_RDONLY|O_DIRECTORY|O_NOFOLLOW) or die "fixture directory open: $!";
fcntl($directory,F_SETFD,FD_CLOEXEC) or die "directory descriptor flags: $!";
my @directory=stat($directory);
S_ISDIR($directory[2]) && $directory[0]==$device && $directory[4]==$owner
    && ($directory[2]&07777)==0700 or die "fixture directory identity changed";
chdir($directory) or die "pinned directory chdir: $!";
sysopen(my $file,$original,O_RDONLY|O_NONBLOCK|O_NOFOLLOW) or die "fixture file open: $!";
fcntl($file,F_SETFD,FD_CLOEXEC) or die "file descriptor flags: $!";
identity(stat($file));
identity(lstat($original));
mkdir($quarantine,0700) or die "exclusive quarantine create: $!";
sysopen(my $retired,$quarantine,O_RDONLY|O_DIRECTORY|O_NOFOLLOW) or die "quarantine directory open: $!";
fcntl($retired,F_SETFD,FD_CLOEXEC) or die "quarantine descriptor flags: $!";
media_observation('before');
my $metadata={device=>$device,inode=>$inode,size=>$size,owner=>$owner,nlink=>1,
    original=>"$parent/$original",quarantine=>"$parent/$quarantine/$original",
    observedAtUnix=>time(),status=>'pinned-original-before-rename',meaning=>'Unattached owned test image; no physical device operation'};
durable_file("$quarantine/before.json",$json->encode($metadata)."\n");
# Both namespaces are root-only and this newly created quarantine is private. Plain
# rename is atomic; exclusion of competing writers comes from that protected namespace
# and serialized maintenance, not a kernel RENAME_EXCL flag.
!lstat("$quarantine/$original") or die "quarantine target exists";
identity(stat($file));
identity(lstat($original));
rename($original,"$quarantine/$original") or die "quarantine rename: $!";
$directory->sync() && $retired->sync() or die "quarantine namespace synchronize: $!";
identity(lstat("$quarantine/$original"));
identity(stat($file));
!lstat($original) or die "original fixture name unexpectedly replaced";
media_observation('quarantined');
my ($consumers,$consumer_status)=capture('/usr/sbin/lsof','-Fp','--',"$parent/$quarantine/$original");
$consumer_status==0 or die "fixture consumer census unavailable: $consumers";
my @consumer_lines=grep { length($_) } split(/\n/,$consumers);
my @consumers=grep { /^p/ } @consumer_lines;
@consumers==1 && $consumers[0] eq "p$$" && !grep { !/\A(?:p[0-9]+|f[0-9]+)\z/ } @consumer_lines
    or die "other fixture consumer exists: $consumers";
_BEFORE_UNLINK_
chdir($retired) or die "pinned quarantine chdir: $!";
identity(lstat($original));
identity(stat($file));
unlink($original)==1 or die "fixture unlink: $!";
my @unlinked=stat($file);
$unlinked[0]==$device && $unlinked[1]==$inode && $unlinked[3]==0 or die "unlink outcome uncertain";
$retired->sync() or die "unlink namespace synchronize: $!";
$metadata->{status}='unlinked-exact-unattached-owned-image';
$metadata->{completedAtUnix}=time();
durable_file('completed.json',$json->encode($metadata)."\n");
$retired->sync() or die "completion evidence namespace synchronize: $!";
close($file) or die "fixture descriptor close: $!";
print $json->encode($metadata),"\n";
'''.replace('_BEFORE_UNLINK_', CLEANUP_FINAL_OBSERVATION)


def settled_journal_check(journal: str = JOURNAL) -> str:
    return f"""PRAGMA trusted_schema=OFF;
ATTACH DATABASE {sql_text('file:' + journal + '?mode=ro')} AS production;
CREATE TEMP TABLE assertion(ok INTEGER NOT NULL CHECK(ok=1));
INSERT INTO assertion VALUES((SELECT count(*) FROM production.operations)=1);
INSERT INTO assertion VALUES((SELECT count(*) FROM before_operation)=1);
INSERT INTO assertion SELECT id={sql_text(OPERATION)} AND principal='501:100022' AND request_id={sql_text(REQUEST)}
AND digest={sql_text(DIGEST)} AND record=X'{BEFORE.hex()}' FROM before_operation;
INSERT INTO assertion VALUES((SELECT count(*) FROM after_operation)=1);
INSERT INTO assertion SELECT p.id=b.id AND p.principal=b.principal AND p.request_id=b.request_id
AND p.digest=b.digest AND p.record=b.record AND json_extract(CAST(p.record AS TEXT),'$.phase')='externallyRemoved'
AND json_extract(CAST(p.record AS TEXT),'$.workerMayExist')=0
AND json_type(CAST(p.record AS TEXT),'$.mount') IS NULL
AND json_array_length(CAST(p.record AS TEXT),'$.events')=11
FROM production.operations p, after_operation b;
INSERT INTO assertion VALUES((SELECT value FROM evidence WHERE key='bootUUID')={sql_text(BOOT_UUID)});
INSERT INTO assertion VALUES((SELECT value FROM evidence WHERE key='beforeSHA256')={sql_text(BEFORE_SHA256)});
INSERT INTO assertion VALUES((SELECT length(value) FROM evidence WHERE key='afterSHA256')=64);
"""


def cleanup_preserved_fixture() -> None:
    # The image's st_dev is independently checked at use against this current root volume;
    # its full fstat tuple is preserved before any namespace mutation.
    program = cleanup_program(str(Path(FIXTURE).parent), 16777232, 128613731, 536870912)
    script = (root_prefix() + absent_checks() + protected_checks([RECEIPT, FIXTURE, *PERL_RUNTIME])
              + sqlite_command(RECEIPT, settled_journal_check()).replace(" -nofollow ", " -nofollow -readonly ", 1)
              + absent_checks()
              + "/usr/bin/perl -e " + shlex.quote(program))
    print(native(shell_command(script)).strip())


def self_test() -> None:
    # Only disposable ordinary-user SQLite files; no native dialogs/service/media actions.
    for variant in ("valid", "changed-byte", "extra-operation"):
        with tempfile.TemporaryDirectory(prefix="terndrive-journal-fixture-") as directory:
            path = str(Path(directory).resolve() / "operations.sqlite")
            receipt = str(Path(directory).resolve() / "receipt.sqlite")
            Path(receipt).touch(mode=0o600, exist_ok=False)
            with sqlite3.connect(path) as db:
                db.execute("CREATE TABLE operations(id TEXT,principal TEXT,request_id TEXT,digest TEXT,record BLOB)")
                value = BEFORE if variant != "changed-byte" else BEFORE + b" "
                db.execute("INSERT INTO operations VALUES(?,?,?,?,?)", (OPERATION, "501:100022", REQUEST, DIGEST, value))
                if variant == "extra-operation":
                    db.execute("INSERT INTO operations VALUES('extra','501:100022','extra','extra',?)", (BEFORE,))
            result = subprocess.run(["/usr/bin/sqlite3", "-noinit", "-nofollow", "-batch", "-bail", receipt], input=settlement_sql(path), text=True, capture_output=True)
            with sqlite3.connect(path) as db:
                blob = db.execute("SELECT record FROM operations WHERE id=?", (OPERATION,)).fetchone()[0]
            if variant == "valid":
                if result.returncode:
                    raise AssertionError(result.stderr)
                verify_after(blob)
                with sqlite3.connect(receipt) as db:
                    assert db.execute("SELECT record FROM before_operation").fetchone()[0] == BEFORE
                command = ["/usr/bin/sqlite3", "-noinit", "-nofollow", "-readonly", "-batch", "-bail", receipt]
                # Image cleanup requires finalized settlement evidence, not merely a changed phase.
                incomplete = subprocess.run(command, input=settled_journal_check(path), text=True, capture_output=True)
                assert incomplete.returncode != 0
                with sqlite3.connect(receipt) as db:
                    db.execute("INSERT INTO evidence VALUES('afterSHA256',?)", (hashlib.sha256(blob).hexdigest(),))
                complete = subprocess.run(command, input=settled_journal_check(path), text=True, capture_output=True)
                assert complete.returncode == 0, complete.stderr
            else:
                assert result.returncode != 0 and blob == value
    report = {"mode": "--helper-recover-legacy-removal-smoke", "status": "legacy-post-reboot-helper-registration-removed",
              "invocationID": "6ED3059A-8750-44D4-8A43-145CD6C66AF6", "observedAt": "2026-09-26T23:10:00Z"}
    validate_unregistration_report(json.dumps(report).encode(), 1790464201)
    for key, value in (("observedAt", "2026-09-26T21:00:00Z"), ("status", "legacy-externally-removed-helper-registration-removed")):
        invalid = dict(report)
        invalid[key] = value
        try:
            validate_unregistration_report(json.dumps(invalid).encode(), 1790464201)
        except ValueError:
            pass
        else:
            raise AssertionError("Stale diagnostic accepted")
    print("PASS: exact settlement preserves history; changed bytes, extra row and stale diagnostic refuse")


def cleanup_self_test() -> None:
    for variant in ("valid", "wrong-inode", "symlink", "quarantine-collision", "interrupted-after-rename"):
        with tempfile.TemporaryDirectory(prefix="terndrive-cleanup-fixture-") as directory:
            parent = Path(directory).resolve()
            image = parent / "owned.dmg"
            image.write_bytes(b"disposable fixture bytes" * 100)
            image.chmod(0o600)
            original = image.stat()
            if variant == "symlink":
                image.rename(parent / "preserved-victim")
                image.symlink_to(parent / "preserved-victim")
            if variant == "quarantine-collision":
                (parent / CLEANUP_DIRECTORY).mkdir(mode=0o700)
            program = cleanup_program(str(parent), original.st_dev,
                                      original.st_ino + (1 if variant == "wrong-inode" else 0), original.st_size, os.getuid())
            # Filesystem fixtures replace only live OS observations; production has no bypass.
            program = program.replace("media_observation('before');", "").replace("media_observation('quarantined');", "")
            program = program.replace(CLEANUP_FINAL_OBSERVATION, "")
            if variant == "interrupted-after-rename":
                program = program.replace("chdir($retired) or die", "die 'injected interruption'; chdir($retired) or die")
            result = subprocess.run(["/usr/bin/env", "-i", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "/usr/bin/perl", "-e", program],
                                    text=True, capture_output=True)
            retired = parent / CLEANUP_DIRECTORY / "owned.dmg"
            if variant == "valid":
                assert result.returncode == 0, result.stderr
                assert not image.exists() and not retired.exists()
                assert (parent / CLEANUP_DIRECTORY / "completed.json").is_file()
            elif variant == "interrupted-after-rename":
                assert result.returncode != 0 and retired.stat().st_ino == original.st_ino
                assert not image.exists() and not (parent / CLEANUP_DIRECTORY / "completed.json").exists()
            else:
                assert result.returncode != 0 and image.stat().st_ino == original.st_ino
    print("PASS: cleanup removes only the pinned fixture; replacement, symlink and quarantine collision refuse; interruption preserves quarantine")


def main() -> None:
    if os.geteuid() == 0:
        raise SystemExit("Run as the ordinary user; only literal system commands use native authorization")
    if hashlib.sha256(BEFORE).hexdigest() != BEFORE_SHA256:
        raise SystemExit("Frozen source predicate does not match its reviewed hash")
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--inspect", action="store_true", help="Native read-only root journal and preserved-image evidence")
    modes.add_argument("--apply-after-unregister", action="store_true", help="Attest successful supported unregister, then settle exact old row")
    modes.add_argument("--self-test", action="store_true", help="Disposable user-owned SQLite and cleanup fixtures only")
    modes.add_argument("--cleanup-preserved-fixture", action="store_true", help="After settlement, remove only the exact unattached retained owned image")
    args = parser.parse_args()
    if args.inspect:
        inspect()
    elif args.apply_after_unregister:
        apply()
    elif args.self_test:
        self_test()
        cleanup_self_test()
    elif args.cleanup_preserved_fixture:
        cleanup_preserved_fixture()
    else:
        print(json.dumps({"status": "preview-only; no commands run", "operation": OPERATION,
                          "expectedRecordSHA256": BEFORE_SHA256, "helperSHA256": HELPER_HASH,
                          "bootUUID": BOOT_UUID, "journal": JOURNAL, "receipt": RECEIPT,
                          "actions": ["--inspect: native read-only evidence", "Complete signed candidate and public SM unregister separately",
                                      "--apply-after-unregister: preserve exact root receipt; append externallyRemoved event 11; clear mount/worker ownership",
                                      "--cleanup-preserved-fixture: separately unlink only the exact unattached retained image after settlement"]}, indent=2))


if __name__ == "__main__":
    main()
