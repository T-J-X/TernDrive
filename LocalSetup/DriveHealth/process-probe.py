#!/usr/bin/env python3
"""Exercise the production inspector process code in an explicit ordinary-file-only harness.

No production flag admits regular files. This harness extracts the exact runner functions,
changes their descriptor-kind check to regular ONLY, and supplies a harmless local child.
"""
import hashlib
import json
import pathlib
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
source = ROOT / 'Packages/MacNTFSCore/Sources/HelperRuntime/DriveHealthExecutor.swift'
text = source.read_text()
fragment = text[text.index('private struct HealthProcessOutput'):text.index('private func verifyHealthExecutable')]
assert fragment.count('S_IFBLK') == 1
fragment = fragment.replace('S_IFBLK', 'S_IFREG')
directory = pathlib.Path(tempfile.mkdtemp(prefix='process-probe-', dir=ROOT / '.local/DriveHealth'))
child = directory / 'child'
(directory / 'child.c').write_text(r'''
#include <unistd.h>
#include <string.h>
#include <signal.h>
int main(int argc, char **argv) {
    char bytes[7];
    if (argc != 3 || strcmp(argv[1], "inspect") || strcmp(argv[2], "1")) return 90;
    if (pread(3, bytes, 7, 0) != 7) return 91;
    if (!memcmp(bytes, "wait!!!", 7)) { signal(SIGTERM, SIG_IGN); for (;;) pause(); }
    if (!memcmp(bytes, "noisy!!", 7)) {
        char large[8192]; memset(large, 'x', sizeof(large));
        for (unsigned i = 0; i < 64; i++) {
            if (write(1, large, sizeof(large)) != sizeof(large) || write(2, large, sizeof(large)) != sizeof(large)) return 94;
        }
        return 0;
    }
    if (memcmp(bytes, "fixture", 7)) return 91;
    if (write(1, "fixture-output\n", 15) != 15) return 92;
    if (write(2, "fixture-diagnostic\n", 19) != 19) return 93;
    return 0;
}
''')
subprocess.run(['/usr/bin/clang', '-Wall', '-Wextra', '-Werror', str(directory / 'child.c'), '-o', str(child)], check=True)
preamble = '''import Foundation
import Darwin
enum HelperFailure: Error { case serviceUnavailable, targetChanged }
enum SmartHealthDecoder { static let maximumOutputBytes = 262144 }
enum DriveHealthProviderConfiguration { static let executable = ''' + json.dumps(str(child)) + ''' }
'''
driver = r'''
let mask = Int(CommandLine.arguments[1])!
let mode = CommandLine.arguments[3]
let original = open(CommandLine.arguments[2], O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
precondition(original >= 0)
let pin = fcntl(original, F_DUPFD_CLOEXEC, 20)
precondition(pin >= 0)
close(original)
for fd: Int32 in 0...2 where mask & (1 << fd) != 0 { close(fd) }
do {
    let result = try runHealthInspector(descriptor: pin, registry: 1)
    close(pin)
    if mode == "noisy" {
        guard result.exitCode == 0, result.stdout.count == 262144, result.truncated, !result.timedOut, !result.ioFailed else { exit(82) }
        exit(0)
    }
    if mode == "timeout" {
        guard result.exitCode == nil, result.timedOut, !result.ioFailed else { exit(83) }
        exit(0)
    }
    guard result.exitCode == 0, result.stdout == Data("fixture-output\n".utf8),
          !result.timedOut, !result.truncated, !result.ioFailed else { exit(80) }
    exit(0)
} catch { exit(81) }
'''
(directory / 'main.swift').write_text(preamble + fragment + driver)
executable = directory / 'probe'
subprocess.run(['/usr/bin/xcrun', 'swiftc', '-swift-version', '6', str(directory / 'main.swift'), '-o', str(executable)], check=True)
fixture = directory / 'source-fixture'
fixture.write_bytes(b'fixture')
for mask in range(8):
    subprocess.run([str(executable), str(mask), str(fixture), 'normal'], check=True, timeout=35,
                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
assert fixture.read_bytes() == b'fixture'
for mode, data in [('noisy', b'noisy!!'), ('timeout', b'wait!!!')]:
    case = directory / mode
    case.write_bytes(data)
    subprocess.run([str(executable), '7', str(case), mode], check=True, timeout=35,
                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    assert case.read_bytes() == data
record = {'runnerSourceSHA256': hashlib.sha256(source.read_bytes()).hexdigest(),
          'closedStandardDescriptorMasks': list(range(8)), 'allPassed': True,
          'boundedOutputPassed': True, 'termIgnoringChildKilledAndReaped': True,
          'explicitHarnessDescriptorKind': 'regular only', 'productionDescriptorKind': 'block only',
          'sourceUnchanged': True, 'physicalMediaOpened': False}
(directory / 'result.json').write_text(json.dumps(record, indent=2) + '\n')
print(json.dumps({'evidence': str(directory / 'result.json'), **record}))
