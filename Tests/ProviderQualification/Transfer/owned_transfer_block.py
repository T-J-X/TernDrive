"""Closed 8 GiB TransferKit fixture, reusing the qualified NTFS block lifecycle."""
import fcntl
import hashlib
import importlib.util
import os
from pathlib import Path
import stat
import struct
import uuid
import zlib

REPO = Path(__file__).resolve().parents[3]
SCRATCH = REPO/'.build/provider-transfer-qualification'
BASE = Path(__file__).resolve().parents[1]/'NTFS/existing_block_fixture.py'
BASE_SHA = '3b73ab7143e2642766820344254597e185771aced9b9495de5bec328cece3c8c'
BYTES = 8_589_934_592
if BASE.resolve() != BASE or hashlib.sha256(BASE.read_bytes()).hexdigest() != BASE_SHA:
    raise RuntimeError('Reviewed owned-block lifecycle source changed')
spec = importlib.util.spec_from_file_location('reviewed_ntfs_block_lifecycle', BASE)
base = importlib.util.module_from_spec(spec); spec.loader.exec_module(base)


class TransferOwnedBlock(base.OwnedBlockFixture):
    @classmethod
    def create(cls, source, expected_sha256):
        source = Path(source)
        if (not os.getuid() or os.getuid() != os.geteuid() or source.resolve() != source or
                source.name != 'owned.raw' or source.parent.parent != SCRATCH or
                not source.parent.name.startswith('fixture-')):
            raise RuntimeError('Fresh private transfer fixture required')
        parent = source.parent.stat(follow_symlinks=False); original = source.stat(follow_symlinks=False)
        def seal(value):
            return (value.st_dev,value.st_ino,value.st_size,value.st_uid,value.st_nlink,value.st_mtime_ns,value.st_ctime_ns)
        if (not stat.S_ISDIR(parent.st_mode) or parent.st_uid != os.getuid() or parent.st_mode & 0o077 or
                not stat.S_ISREG(original.st_mode) or original.st_uid != os.getuid() or original.st_nlink != 1 or
                original.st_size != BYTES or base.digest(source) != expected_sha256):
            raise RuntimeError('Owned source identity/hash differs')
        self = cls(); self.root = source.parent/'owned-block'; self.root.mkdir(mode=0o700)
        self.image = self.root/'gpt.raw'; self.mount = source.parent/'mount'
        self.partition_fd = self.whole_pin = None
        self.whole_device = self.partition_device = self.media_identity = None
        self.report = {'status':'creating', 'filesystem':'ntfs', 'source':str(source),
            'sourceSHA256':expected_sha256, 'image':str(self.image), 'physicalDeviceTouched':False,
            'partitionOffset':1_048_576, 'partitionBytes':BYTES, 'baseLifecycleSHA256':BASE_SHA}
        sectors = BYTES//512 + 4096; first = 2048; last = first + BYTES//512 - 1
        partition_id = uuid.uuid4(); disk_id = uuid.uuid4()
        entries = struct.pack('<16s16sQQQ72s', uuid.UUID('ebd0a0a2-b9e5-4433-87c0-68b6b72699c7').bytes_le,
            partition_id.bytes_le, first, last, 0, 'TernDrive Transfer'.encode('utf-16le').ljust(72,b'\0')).ljust(16384,b'\0')
        def header(current, backup, array):
            data = bytearray(struct.pack('<8sIIIIQQQQ16sQIII',b'EFI PART',0x10000,92,0,0,
                current,backup,34,sectors-34,disk_id.bytes_le,array,128,128,zlib.crc32(entries)))
            struct.pack_into('<I',data,16,zlib.crc32(data)); return bytes(data).ljust(512,b'\0')
        mbr=bytearray(512)
        mbr[446:462]=struct.pack('<B3sB3sII',0,b'\0\2\0',0xee,b'\xff\xff\xff',1,sectors-1)
        mbr[510:512]=b'\x55\xaa'
        with self.image.open('xb') as target:
            target.truncate(sectors*512)
            for offset,data in [(0,mbr),(512,header(1,sectors-1,2)),(1024,entries),
                                ((sectors-33)*512,entries),((sectors-1)*512,header(sectors-1,1,sectors-33))]:
                target.seek(offset); target.write(data)
            zero=bytes(1_048_576); offset=0
            with source.open('rb') as incoming:
                if seal(os.fstat(incoming.fileno())) != seal(original):
                    raise RuntimeError('Source changed before GPT extent copy')
                while data:=incoming.read(len(zero)):
                    # Preserve holes in the host fixture; logical partition bytes are exact.
                    if data != zero[:len(data)]: target.seek(first*512+offset); target.write(data)
                    offset+=len(data)
                if offset!=BYTES or seal(os.fstat(incoming.fileno()))!=seal(original):
                    raise RuntimeError('Source changed during GPT extent copy')
            target.flush(); os.fsync(target.fileno())
        self.image_identity=self.image.stat(follow_symlinks=False)
        self.report.update(status='prepared', imageIdentity={'dev':self.image_identity.st_dev,
            'ino':self.image_identity.st_ino,'size':self.image_identity.st_size},
            imageSHA256Before=base.digest(self.image),partitionUUID=str(partition_id).upper(),imageBytes=sectors*512)
        self.save(); return self

    def verify_partition_copy(self):
        """Before worker launch, hash every block through the exclusive retained FD."""
        self.revalidate(); state=os.fstat(self.partition_fd)
        if not stat.S_ISBLK(state.st_mode) or fcntl.fcntl(self.partition_fd,fcntl.F_GETFL)&os.O_ACCMODE!=os.O_RDWR:
            raise RuntimeError('Exclusive writable block descriptor required')
        digest=hashlib.sha256(); offset=0
        while offset<BYTES:
            self.revalidate() if offset % (1_073_741_824) == 0 else None
            data=os.pread(self.partition_fd,min(4_194_304,BYTES-offset),offset)
            if not data: raise RuntimeError('Short owned partition read')
            digest.update(data); offset+=len(data)
        self.revalidate()
        observed=digest.hexdigest()
        if observed!=self.report['sourceSHA256']: raise RuntimeError('Attached partition differs from complete source')
        self.report['completePartitionBeforeWriteSHA256']=observed
        self.report['completePartitionBytesVerified']=offset; self.save()
