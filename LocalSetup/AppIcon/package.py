#!/usr/bin/env python3
"""Package reviewed image_gen outputs using native sips resizing only; no creative image edits."""
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
BRANDING = ROOT / 'App/Resources/Branding'
ICONS = ROOT / 'App/Resources/Assets.xcassets/AppIcon.appiconset'
ALTERNATES = ROOT / 'App/Resources/AlternateAppIcons'


def sha256(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def png(path, size=None):
    data = path.read_bytes()
    if data[:8] != b'\x89PNG\r\n\x1a\n' or data[12:16] != b'IHDR':
        raise ValueError(f'Not PNG: {path}')
    width, height, depth, kind = struct.unpack('>IIBB', data[16:26])
    if width != height or depth != 8 or kind != 6 or (size and width != size):
        raise ValueError(f'Expected square 8-bit RGBA PNG: {path} ({width}, {height}, {depth}, {kind})')
    return {'width': width, 'height': height, 'bitsPerSample': depth, 'colorType': kind, 'sha256': sha256(path)}


def resize(source, destination, size):
    subprocess.run(['/usr/bin/sips', '--resampleHeightWidth', str(size), str(size),
                    str(source), '--out', str(destination)], check=True, capture_output=True)
    return png(destination, size)


def main():
    generated = json.loads((HERE / 'generation.json').read_text())
    names = ['teal', 'midnight', 'ice', 'copper', 'forest', 'purple']
    if set(generated['variants']) != set(names):
        raise ValueError('Six approved variants required')
    for variant in generated['variants'].values():
        png(Path(variant['path']))
    contents = json.loads((ICONS / 'Contents.json').read_text())
    if len(contents['images']) != 10 or any(entry['idiom'] != 'mac' for entry in contents['images']):
        raise ValueError('Expected original ten macOS app icon slots')
    stamp = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H%M%SZ')
    backup = BRANDING / 'Previous' / stamp
    backup.mkdir(parents=True, exist_ok=False)
    shutil.copytree(ICONS, backup / 'AppIcon.appiconset')
    old_master = BRANDING / 'TernDrive-icon-master.png'
    shutil.copy2(old_master, backup / old_master.name)
    if ALTERNATES.exists():
        shutil.copytree(ALTERNATES, backup / 'AlternateAppIcons')
    sources = BRANDING / 'Generated' / stamp
    sources.mkdir(parents=True, exist_ok=False)
    ALTERNATES.mkdir(parents=True, exist_ok=True)
    record = {'schema': 1, 'createdAtUTC': stamp, 'generator': 'built-in image_gen',
              'packaging': 'Native /usr/bin/sips resizing only; creative edits were image_gen outputs.',
              'reference': str(Path(generated['reference'])),
              'referenceSHA256': sha256(Path(generated['reference'])),
              'previousAssets': str(backup.relative_to(ROOT)), 'generated': {}, 'variants': {}, 'appIconSlots': {}}
    shutil.copy2(generated['reference'], sources / 'user-reference.jpg')
    for name in names:
        variant = generated['variants'][name]
        source = sources / (name + '.png')
        shutil.copy2(variant['path'], source)
        record['generated'][name] = {**png(source), 'path': str(source.relative_to(ROOT)), 'prompt': variant['prompt']}
        output = ALTERNATES / (name + '.png')
        record['variants'][name] = {**resize(source, output, 1024), 'path': str(output.relative_to(ROOT))}
    shutil.copy2(ALTERNATES / 'teal.png', old_master)
    record['master'] = {**png(old_master, 1024), 'path': str(old_master.relative_to(ROOT))}
    for entry in contents['images']:
        dimension = int(entry['size'].split('x')[0]) * int(entry['scale'].removesuffix('x'))
        output = ICONS / entry['filename']
        record['appIconSlots'][entry['filename']] = resize(old_master, output, dimension)
    record['contentsSHA256'] = sha256(ICONS / 'Contents.json')
    (HERE / 'provenance.json').write_text(json.dumps(record, indent=2) + '\n')
    print(json.dumps({'master': record['master'], 'previousAssets': record['previousAssets'],
                      'variants': record['variants'], 'slots': len(record['appIconSlots'])}, indent=2))

if __name__ == '__main__':
    main()
