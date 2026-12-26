#!/usr/bin/env python3
"""Bounded attrlist admission/refusal proof; creates only private regular images."""
import argparse
import json
import os
from pathlib import Path
import stat
import struct
import subprocess
import tempfile
import time
from existing_admission import ROOT, SCRATCH, candidate, probe, sha
from qualify_readonly_health import SOURCE, ENV, construct
from qualify_readonly_feature_inventory import attributes, decode_record
from native_xattrs_finder import mount_row

SIZE = 64*1024*1024


class OwnedMFT:
    """Independent fixture editor, never used in a production admission path."""
    def __init__(self, fd):
        self.fd = fd
        value = os.fstat(fd)
        if not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid() or value.st_nlink != 1 or value.st_size != SIZE:
            raise RuntimeError('Fresh regular fixture required')
        boot = os.pread(fd, 512, 0)
        if boot[3:11] != b'NTFS    ' or boot[13] != 8:
            raise RuntimeError('Fixture geometry')
        first = decode_record(os.pread(fd, 1024, struct.unpack_from('<Q', boot, 48)[0]*4096))
        offset, _, length = next(x for x in attributes(first) if x[1] == 0x80 and first[x[0]+9] == 0)
        self.runs = self.runs_for(first, offset, length)
        self.slots = struct.unpack_from('<Q', first, offset+48)[0]//1024
        self.base = 64
        self.raw, self.record_data = self.record(self.base)
        lists = [(o, n) for o, kind, n in attributes(self.record_data) if kind == 0x20]
        if len(lists) != 1:
            raise RuntimeError('Constructed file must have one attribute list')
        self.list_offset, self.list_length = lists[0]
        offset = self.list_offset
        self.resident = not self.record_data[offset+8]
        if self.resident:
            self.list_size = struct.unpack_from('<I', self.record_data, offset+16)[0]
            start = offset+struct.unpack_from('<H', self.record_data, offset+20)[0]
            self.list_data = bytearray(self.record_data[start:start+self.list_size])
            self.list_runs = None
        else:
            self.list_size = struct.unpack_from('<Q', self.record_data, offset+48)[0]
            self.list_runs = self.runs_for(self.record_data, offset, self.list_length)
            self.list_data = bytearray(self.read_runs(self.list_runs, 0, self.list_size))
        if not 32 <= self.list_size <= 65536:
            raise RuntimeError('Constructed list bound')
        self.entries = []
        cursor = 0
        while cursor < self.list_size:
            length = struct.unpack_from('<H', self.list_data, cursor+4)[0]
            if length < 32 or length % 8 or cursor+length > self.list_size:
                raise RuntimeError('Constructed entry bounds')
            self.entries.append((cursor, length)); cursor += length
        self.ext_entry = next(o for o, _ in self.entries
                              if struct.unpack_from('<Q', self.list_data, o+16)[0] & ((1<<48)-1) != self.base)
        self.extension = struct.unpack_from('<Q', self.list_data, self.ext_entry+16)[0] & ((1<<48)-1)

    def runs_for(self, record, offset, length):
        if record[offset+8] != 1:
            raise RuntimeError('Expected nonresident fixture stream')
        cursor = offset+struct.unpack_from('<H', record, offset+32)[0]
        logical = lcn = 0; runs = []
        while cursor < offset+length and record[cursor]:
            nb, db = record[cursor] & 15, record[cursor] >> 4
            if not 1 <= nb <= 8 or not 1 <= db <= 8 or cursor+1+nb+db >= offset+length:
                raise RuntimeError('Fixture run bounds')
            count = int.from_bytes(record[cursor+1:cursor+1+nb], 'little')
            lcn += int.from_bytes(record[cursor+1+nb:cursor+1+nb+db], 'little', signed=True)
            if not count or lcn < 0 or (lcn+count)*4096 > SIZE:
                raise RuntimeError('Fixture physical bound')
            runs.append((logical, logical+count*4096, lcn*4096))
            logical += count*4096; cursor += 1+nb+db
        return runs

    def read_runs(self, runs, offset, size):
        result = bytearray()
        while size:
            low, high, physical = next(run for run in runs if run[0] <= offset < run[1])
            count = min(size, high-offset)
            data = os.pread(self.fd, count, physical+offset-low)
            if len(data) != count:
                raise RuntimeError('Short fixture read')
            result += data; size -= count; offset += count
        return result

    def write_runs(self, runs, offset, data):
        cursor = 0
        while cursor < len(data):
            low, high, physical = next(run for run in runs if run[0] <= offset < run[1])
            count = min(len(data)-cursor, high-offset)
            if os.pwrite(self.fd, data[cursor:cursor+count], physical+offset-low) != count:
                raise RuntimeError('Short fixture write')
            cursor += count; offset += count

    def record(self, number):
        if not 0 <= number < self.slots:
            raise RuntimeError('Fixture record bound')
        raw = self.read_runs(self.runs, number*1024, 1024)
        return raw, decode_record(raw)

    def write_record(self, number, raw, decoded):
        usa, count = struct.unpack_from('<HH', raw, 4)
        encoded = bytearray(decoded)
        for index in range(1, count):
            end = index*512-2
            encoded[usa+2*index:usa+2*index+2] = decoded[end:end+2]
            encoded[end:end+2] = raw[usa:usa+2]
        self.write_runs(self.runs, number*1024, encoded)

    def store_list(self):
        if self.resident:
            start = self.list_offset+struct.unpack_from('<H', self.record_data, self.list_offset+20)[0]
            self.record_data[start:start+self.list_size] = self.list_data
            self.write_record(self.base, self.raw, self.record_data)
        else:
            self.write_runs(self.list_runs, 0, self.list_data)

    def corrupt(self, kind):
        offset = self.ext_entry; entry = self.list_data
        if kind == 'list-short-entry': struct.pack_into('<H', entry, offset+4, 24)
        elif kind == 'list-long-entry': struct.pack_into('<H', entry, offset+4, 65528)
        elif kind == 'list-name-outside': entry[offset+6] = 255
        elif kind == 'list-name-misaligned': entry[offset+7] = 27
        elif kind == 'list-stale-sequence': entry[offset+22] ^= 1
        elif kind == 'list-inactive-reference':
            _, record = self.record(0)
            o, _, n = next(item for item in attributes(record) if item[1] == 0xb0)
            if record[o+8]:
                size = struct.unpack_from('<Q', record, o+48)[0]
                bitmap = self.read_runs(self.runs_for(record, o, n), 0, size)
            else:
                size = struct.unpack_from('<I', record, o+16)[0]
                start = o+struct.unpack_from('<H', record, o+20)[0]
                bitmap = record[start:start+size]
            inactive = next(index for index in range(16, self.slots) if not bitmap[index//8] & (1<<(index%8)))
            struct.pack_into('<Q', entry, offset+16, (1<<48)|inactive)
        elif kind == 'list-nonzero-padding':
            position, length = next((o,n) for o,n in self.entries if self.list_data[o+7]+2*self.list_data[o+6]<n)
            entry[position+length-1] = 1
        elif kind == 'list-wrong-owner': struct.pack_into('<Q', entry, offset+16, (1<<48)|5)
        elif kind == 'list-wrong-instance': struct.pack_into('<H', entry, offset+24, 65535)
        elif kind == 'list-wrong-type': struct.pack_into('<I', entry, offset, 0x70)
        elif kind == 'list-nested-self-reference': struct.pack_into('<I', entry, offset, 0x20)
        elif kind == 'list-split-vcn': struct.pack_into('<Q', entry, offset+8, 1)
        elif kind == 'list-duplicate-entry':
            first, second = next((left, right) for left, right in zip(self.entries, self.entries[1:]) if left[1] == right[1])
            entry[second[0]:second[0]+second[1]] = entry[first[0]:first[0]+first[1]]
        elif kind in ('extension-self-cycle', 'extension-owner-sequence', 'extension-owner-other', 'extension-inactive'):
            raw, record = self.record(self.extension)
            if kind == 'extension-self-cycle': struct.pack_into('<Q', record, 32, (1<<48)|self.extension)
            elif kind == 'extension-owner-sequence': record[38] ^= 1
            elif kind == 'extension-owner-other': struct.pack_into('<Q', record, 32, (1<<48)|5)
            else: struct.pack_into('<H', record, 22, 0)
            self.write_record(self.extension, raw, record); return
        elif kind in ('list-incomplete-coverage', 'list-oversize', 'list-uninitialized'):
            if self.resident:
                raise RuntimeError('This construction must produce a nonresident list')
            if kind == 'list-incomplete-coverage':
                length = self.entries[-1][0]
                struct.pack_into('<QQ', self.record_data, self.list_offset+48, length, length)
            elif kind == 'list-oversize': struct.pack_into('<Q', self.record_data, self.list_offset+48, 65537)
            else: struct.pack_into('<Q', self.record_data, self.list_offset+56, self.list_size-1)
            self.write_record(self.base, self.raw, self.record_data); return
        else: raise RuntimeError('Unknown corruption')
        self.store_list()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run-owned-attribute-lists', action='store_true', required=True)
    parser.add_argument('--signed-local1', action='store_true')
    args = parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid():
        raise SystemExit('Ordinary user required')
    build = candidate(args.signed_local1)
    directory = Path(tempfile.mkdtemp(prefix='attribute-lists-', dir=SCRATCH))
    seed = directory/'seed.raw'
    with seed.open('xb') as output: output.truncate(SIZE)
    construct([str(SOURCE/'ntfsprogs/mkntfs'), '-F', '-Q', '-s', '512', '-c', '4096', str(seed)], directory, 'format')
    payload = directory/'payload'; payload.write_bytes(b'Owned ordinary named attribute\0'*9)
    construct([str(SOURCE/'ntfsprogs/ntfscp'), str(seed), str(payload), '/list.bin'], directory, 'populate')
    for index in range(12):
        construct([str(SOURCE/'ntfsprogs/ntfscp'), '-N', f'user.terndrive.attribute{index:02d}',
                   str(seed), str(payload), '/list.bin'], directory, f'attribute-{index}')
    kinds = ['valid-attribute-list', 'list-short-entry', 'list-long-entry', 'list-name-outside',
             'list-name-misaligned', 'list-nonzero-padding', 'list-stale-sequence', 'list-inactive-reference', 'list-wrong-owner',
             'list-wrong-instance', 'list-wrong-type', 'list-nested-self-reference', 'list-split-vcn',
             'list-duplicate-entry', 'extension-self-cycle', 'extension-owner-sequence',
             'extension-owner-other', 'extension-inactive', 'list-incomplete-coverage',
             'list-oversize', 'list-uninitialized']
    rows = []
    for kind in kinds:
        case = directory/kind; case.mkdir(mode=0o700); image = case/'owned.raw'
        subprocess.run(['/bin/cp', '-c', str(seed), str(image)], check=True, env=ENV)
        rw = os.open(image, os.O_RDWR | os.O_NOFOLLOW); ro = os.open(image, os.O_RDONLY | os.O_NOFOLLOW)
        worker = None
        try:
            fixture = OwnedMFT(rw)
            if kind != 'valid-attribute-list': fixture.corrupt(kind)
            os.fsync(rw); before = sha(image)
            code, report, error = probe(Path(build['probe']), case, rw, ro)
            after = sha(image); accepted = kind == 'valid-attribute-list'
            row = dict(case=kind, exit=code, report=report, stderr=error,
                       beforeSHA256=before, afterSHA256=after, expectedAccepted=accepted,
                       listBytes=fixture.list_size, listEntries=len(fixture.entries))
            passed = code == (0 if accepted else 78) and report['accepted'] == accepted and report['writeAttempts'] == 0 and before == after
            if not accepted:
                if rw != 3 or ro != 4: raise RuntimeError('Fixed worker descriptor ABI')
                mountpoint = case/'mount'; mountpoint.mkdir(mode=0o700)
                options = f'rw,norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,uid={os.getuid()},gid={os.getgid()},fmask=0177,dmask=0077,usermapping=/dev/null,local,native_xattr,streams_interface=openxattr'
                with (case/'worker.log').open('xb') as log:
                    worker = subprocess.Popen([build['worker'], '-o', options, '/dev/fd/3', str(mountpoint)],
                                              pass_fds=(3,4), env=ENV, stdin=subprocess.DEVNULL,
                                              stdout=log, stderr=log, start_new_session=True)
                deadline = time.monotonic()+20
                while worker.poll() is None and time.monotonic() < deadline: time.sleep(.05)
                log = (case/'worker.log').read_text(errors='replace')[:32768]
                mounted = mount_row(mountpoint); live = worker.poll() is None
                worker_pass = worker.poll() == 78 and not mounted and not live and sha(image) == before and 'TERNDRIVE_EXISTING_REFUSED_V1 reason=' in log and ' writes=0\n' in log and 'TERNDRIVE_EXISTING_ADMITTED_V1' not in log
                row['worker'] = dict(exit=worker.poll(), log=log, remainingMount=mounted, workerPreservedIfAlive=live, passed=worker_pass)
                passed = passed and worker_pass
                if mounted or live:
                    row['passed'] = False; rows.append(row); break
            row['passed'] = passed; rows.append(row)
            print(json.dumps(dict(case=kind, passed=passed, reason=report['reason'])), flush=True)
        finally:
            os.close(ro); os.close(rw)
    result = dict(status='passed-attribute-list-admission-and-refusal-subset' if len(rows)==len(kinds) and all(r['passed'] for r in rows) else 'failed',
                  candidateBuild=build, cases=rows, sourceSHA256=sha(Path(__file__)),
                  constructorSHA256={name:sha(SOURCE/'ntfsprogs'/name) for name in ['mkntfs','ntfscp']},
                  physicalDeviceTouched=False, sourceSeedSHA256=sha(seed))
    (directory/'result.json').write_text(json.dumps(result, indent=2)+'\n')
    print(json.dumps(dict(status=result['status'], result=str(directory/'result.json'))))
    if result['status']=='failed': raise SystemExit(1)


if __name__ == '__main__': main()
