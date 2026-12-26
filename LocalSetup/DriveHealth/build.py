#!/usr/bin/env python3
"""Build the closed, read-only smartmontools 7.5 adapter. Never installs or probes a disk."""
import argparse
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[1]
ARCHIVE_SHA256 = '690b83ca331378da9ea0d9d61008c4b22dde391387b9bbad7f29387f2595f76e'
URL = 'https://downloads.sourceforge.net/project/smartmontools/smartmontools/7.5/smartmontools-7.5.tar.gz'

def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()

def replace_once(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError('pinned source replacement does not match exactly: ' + old[:80])
    return text.replace(old, new, 1)

def replace_function(text, start, end, replacement):
    if text.count(start) != 1 or text.count(end) != 1:
        raise RuntimeError('pinned function boundary mismatch')
    return text[:text.index(start)] + replacement + '\n\n' + text[text.index(end):]

def patch_source(source):
    main = source / 'smartctl.cpp'
    text = main.read_text()
    text = replace_once(text, 'int main(int argc, char **argv)', 'int td_health_smartctl_main(int argc, char **argv)')
    text = replace_once(text, 'bool use_default_db = true;', 'bool use_default_db = false;')
    main.write_text(text)
    darwin = source / 'os_darwin.cpp'
    text = darwin.read_text()
    text = replace_once(text, '#include "dev_interface.h"', '#include "dev_interface.h"\n#include "health-bound-device.h"')
    text = replace_function(text, 'bool darwin_smart_device::open()', 'bool darwin_smart_device::close()', r'''
bool darwin_smart_device::open()
{
  if (strcmp(m_mode, "ATA") && strcmp(m_mode, "NVME")) return set_err(EINVAL, "Unsupported interface");
  size_t devnum;
  for (devnum = 0; devnum < sizeof(devices) / sizeof(devices[0]); devnum++)
    if (!devices[devnum].ioob) break;
  if (devnum == sizeof(devices) / sizeof(devices[0])) return set_err(EMFILE, "Interface limit");
  io_service_t disk = td_health_media();
  if (!disk) return set_err(ENODEV, "Bound media unavailable");
  unsigned depth = 0;
  while (!is_smart_capable(disk, m_mode)) {
    io_service_t parent = IO_OBJECT_NULL;
    IOReturn result = IORegistryEntryGetParentEntry(disk, kIOServicePlane, &parent);
    IOObjectRelease(disk); disk = parent;
    if (result != KERN_SUCCESS || !disk || ++depth > 64) {
      if (disk) IOObjectRelease(disk);
      return set_err(ENODEV, "Native SMART interface unsupported");
    }
  }
  if (!td_health_bound()) { IOObjectRelease(disk); return set_err(ENODEV, "Bound media changed"); }
  IOCFPlugInInterface **plugin = NULL;
  void *smart = NULL;
  SInt32 score = 0;
  CFUUIDRef pluginType = !strcmp(m_mode, "ATA") ? kIOATASMARTUserClientTypeID : kIONVMeSMARTUserClientTypeID;
  CFUUIDRef interfaceType = !strcmp(m_mode, "ATA") ? kIOATASMARTInterfaceID : kIONVMeSMARTInterfaceID;
  IOReturn result = IOCreatePlugInInterfaceForService(disk, pluginType, kIOCFPlugInInterfaceID, &plugin, &score);
  if (result != KERN_SUCCESS || !plugin ||
      (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(interfaceType), &smart) != S_OK || !smart) {
    if (plugin) IODestroyPlugInInterface(plugin);
    IOObjectRelease(disk);
    return set_err(ENOSYS, "Native SMART interface unavailable");
  }
  devices[devnum].ioob = disk;
  devices[devnum].plugin = plugin;
  devices[devnum].smartIf = !strcmp(m_mode, "ATA") ? (IOATASMARTInterface **)smart : NULL;
  devices[devnum].smartIfNVMe = !strcmp(m_mode, "NVME") ? (IONVMeSMARTInterface **)smart : NULL;
  m_fd = devnum;
  return true;
}''')
    text = replace_function(text, 'smart_device * darwin_smart_interface::autodetect_smart_device(const char * name)',
                            'static void free_devnames(', r'''
smart_device * darwin_smart_interface::autodetect_smart_device(const char * name)
{
  const char *types[] = {"ATA", "NVME"};
  for (unsigned type = 0; type < 2; type++) {
    io_service_t disk = td_health_media();
    for (unsigned depth = 0; disk && depth < 64; depth++) {
      bool capable = is_smart_capable(disk, types[type]);
      io_service_t parent = IO_OBJECT_NULL;
      if (!capable) IORegistryEntryGetParentEntry(disk, kIOServicePlane, &parent);
      IOObjectRelease(disk);
      if (capable) {
        if (!type) return new darwin_ata_device(this, name, "");
        return new darwin_nvme_device(this, name, "", 0);
      }
      disk = parent;
    }
    if (disk) IOObjectRelease(disk);
  }
  return new darwin_ata_device(this, name, "");
}''')
    text = replace_once(text, 'bool darwin_ata_device::ata_pass_through(const ata_cmd_in & in, ata_cmd_out & out)\n{',
        'bool darwin_ata_device::ata_pass_through(const ata_cmd_in & in, ata_cmd_out & out)\n{\n'
        '  if (!td_health_ata_allowed(in.in_regs.command, in.in_regs.features, in.direction, in.size))\n'
        '    return set_err(EPERM, "Read-only health command refused");\n'
        '  if (!td_health_bound()) return set_err(ENODEV, "Bound media changed");')
    text = replace_once(text, 'bool darwin_nvme_device::nvme_pass_through(const nvme_cmd_in & in, nvme_cmd_out & out)\n{',
        'bool darwin_nvme_device::nvme_pass_through(const nvme_cmd_in & in, nvme_cmd_out & out)\n{\n'
        '  if (!td_health_nvme_allowed(in.opcode, in.cdw10, in.size))\n'
        '    return set_err(EPERM, "Read-only health command refused");\n'
        '  if (!td_health_bound()) return set_err(ENODEV, "Bound media changed");')
    # Physically remove all state-changing Darwin calls as defense in depth.
    begin = text.index('    case ATA_SET_FEATURES:')
    end = text.index('    case ATA_SMART_CMD:', begin)
    text = text[:begin] + text[end:]
    begin = text.index('      case ATA_SMART_WRITE_LOG_SECTOR:')
    end = text.index('      case ATA_SMART_STATUS:', begin)
    text = text[:begin] + text[end:]
    begin = text.index('      case ATA_SMART_AUTOSAVE:')
    end = text.index('      case ATA_SMART_AUTO_OFFLINE:', begin)
    text = text[:begin] + text[end:]
    for forbidden in ('SMARTWriteLogAtAddress', 'SMARTEnableDisable', 'SMARTExecuteOffLine', 'IORegistryEntrySetCFProperty'):
        if forbidden in text: raise RuntimeError('state-changing Darwin call remains: ' + forbidden)
    darwin.write_text(text)
    makefile = source / 'Makefile.am'
    makefile.write_text(replace_once(makefile.read_text(), 'smartctl.cpp \\', 'smartctl.cpp \\\n        health-main.cpp \\'))
    makefile = source / 'Makefile.in'
    text = makefile.read_text()
    text = replace_once(text, 'am_smartctl_OBJECTS = smartctl.$(OBJEXT)', 'am_smartctl_OBJECTS = health-main.$(OBJEXT) smartctl.$(OBJEXT)')
    makefile.write_text(text)
    for name in ('health-main.cpp', 'health-bound-device.h', 'health-command-policy.h'):
        shutil.copyfile(HERE / name, source / name)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build', action='store_true', required=True)
    parser.parse_args()
    root = REPO / '.local/DriveHealth'
    root.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(root).free < 10 * 1024**3: raise SystemExit('10 GiB free-space floor')
    archive = root / 'smartmontools-7.5.tar.gz'
    if not archive.exists():
        with urllib.request.urlopen(URL, timeout=30) as response: data = response.read(16 * 1024**2)
        if hashlib.sha256(data).hexdigest() != ARCHIVE_SHA256: raise SystemExit('upstream archive digest mismatch')
        archive.write_bytes(data)
    if digest(archive) != ARCHIVE_SHA256: raise SystemExit('upstream archive digest mismatch')
    candidate = pathlib.Path(tempfile.mkdtemp(prefix='candidate-', dir=root))
    with tarfile.open(archive) as tar: tar.extractall(candidate, filter='data')
    source = candidate / 'smartmontools-7.5'
    patch_source(source)
    environment = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL': 'C', 'TZ': 'UTC',
                   'CC': '/usr/bin/clang', 'CXX': '/usr/bin/clang++', 'CXXFLAGS': '-O2 -g -std=c++11'}
    configure = ['./configure', '--without-drivedbdir', '--without-update-smart-drivedb', '--without-libcap-ng',
                 '--without-selinux', '--without-libsystemd', '--with-nvme-devicescan=no']
    log = candidate / 'build.log'
    with log.open('w') as stream:
        subprocess.run(configure, cwd=source, env=environment, stdout=stream, stderr=subprocess.STDOUT, check=True)
        # Generated Makefile.in is edited directly; do not regenerate using host autotools.
        for name in ('Makefile.in', 'Makefile'):
            os.utime(source / name, None)
        subprocess.run(['/usr/bin/make', '-j2', 'smartctl'], cwd=source, env=environment,
                       stdout=stream, stderr=subprocess.STDOUT, check=True)
    (candidate / 'bin').mkdir()
    output = candidate / 'bin/terndrive-health-readonly'
    shutil.copyfile(source / 'smartctl', output)
    output.chmod(0o755)
    dependencies = subprocess.check_output(['/usr/bin/otool', '-L', str(output)], text=True)
    for line in dependencies.splitlines()[1:]:
        name = line.strip().split(' (')[0]
        if not name.startswith(('/usr/lib/', '/System/Library/Frameworks/')):
            raise RuntimeError('unprotected runtime dependency: ' + name)
    check = subprocess.check_output([str(output), '--self-check'], text=True).strip()
    record = {'schema': 1, 'version': '7.5', 'archiveSHA256': ARCHIVE_SHA256,
              'provider': str(output), 'providerSHA256': digest(output), 'dependencies': dependencies,
              'selfCheck': check, 'configure': configure, 'physicalMediaProbed': False, 'installed': False,
              'overlayHashes': {p.name: digest(p) for p in sorted(HERE.iterdir()) if p.is_file()},
              'compiledSourceHashes': {p.name: digest(p) for p in sorted(source.iterdir())
                  if p.suffix in ('.cpp', '.h') or p.name in ('Makefile', 'config.h')}}
    (candidate / 'build-record.json').write_text(json.dumps(record, indent=2) + '\n')
    print(json.dumps({'candidate': str(candidate), 'binary': str(output), 'sha256': digest(output)}))

if __name__ == '__main__': main()
