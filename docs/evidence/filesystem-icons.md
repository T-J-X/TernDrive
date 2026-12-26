# Filesystem icons — 27 September 2026

## App artwork

The device sidebar, detail header/volume list and menu volume/operation rows now
use a shared vector drive icon with an explicit filesystem plaque. The plaque
comes from the discovered `FilesystemKind`, not the volume label or mount path.
NTFS, FAT12/16/32, exFAT, APFS, HFS+, BitLocker, ext2/3/4 and Btrfs have distinct
text labels. Unknown/other filesystems and devices with multiple volumes retain
a generic icon. Identifying ext/Btrfs does not establish a mount or format
capability. Accessibility retains the volume name and adds the filesystem value.

The [artwork generator](../../LocalSetup/FilesystemIcons/README.md) compiled with
Swift 6 and complete concurrency checking. Its light/dark contact sheet was
inspected at 32/64 points. The host `.icns` contains ten representations from
16–512 points at 1×/2×. The app keeps semantic secondary styling for the drive;
the host raster uses fixed neutral gray so its silhouette remains visible on a
dark desktop. [Provenance](../../LocalSetup/FilesystemIcons/provenance.json)
binds the generated asset and its source. No code writes a volume icon onto
attached user media.

## Desktop icon source finding

The official macFUSE [mount-option documentation](https://github.com/macfuse/macfuse/wiki/Mount-Options#volicon)
supports `volicon=PATH` for a desktop volume icon. Its library simulates the root
`.VolumeIcon.icns` and FinderInfo. The macFUSE 5.4 release pins Library-2 commit
`fe59bf43f1a2f249ed8d82c7d28739121ee703a2`:

- [`fuse.c:5621`](https://github.com/macfuse/library/blob/fe59bf43f1a2f249ed8d82c7d28739121ee703a2/lib/fuse.c#L5621)
  automatically enables this shim with macFUSE's own icon when no icon path is
  supplied. This behavior therefore already applies to the current worker.
- [`volicon.c:104`](https://github.com/macfuse/library/blob/fe59bf43f1a2f249ed8d82c7d28739121ee703a2/lib/modules/volicon.c#L104)
  masks an existing root `.VolumeIcon.icns` with synthesized read-only bytes.
  Mutations of that exact path are refused. Its original contents remain on
  disk but are not visible through the shim.
- [`volicon.c:386`](https://github.com/macfuse/library/blob/fe59bf43f1a2f249ed8d82c7d28739121ee703a2/lib/modules/volicon.c#L386)
  forces the custom-icon bit when a caller sets root FinderInfo. Reads also
  present that bit, and root FinderInfo removal is refused. This is not
  transparent root metadata behavior.

The unmodified NTFS-3G worker sends `parsed_options` into `fuse_mount()`, then
builds separate cache/debug-only arguments for `fuse_new()` in
`src/ntfs-3g.c:4244–4281`. Consequently, adding a launcher `volicon=` option alone
does not change its icon: the library never receives that option. The initial
owned-image checks reproduced this failure.

The bounded [Darwin adapter patch](../../LocalSetup/NTFS/volume-icon-option.patch)
forwards only the `volicon` option into the library layer. It rejects missing,
empty, duplicate and oversized values before allocating the path, and escapes
decoded commas/backslashes when constructing the single forwarded option.
It does not forward other mount options, change the descriptor adapter, select
media or grant privileges. The protected launcher must independently supply its
fixed trusted icon path; the ordinary-user engine retains a normal path option.

## Passed isolated candidate subset

The [candidate build script](../../LocalSetup/NTFS/build-volume-icon-candidate.py)
extracted the pinned upstream archive into a new private source directory,
applied the existing descriptor patch and the new icon patch, and retained the
frozen source/binaries. Eleven [real-library argument tests](../../Tests/ProviderQualification/NTFS/volume_icon_option_test.c)
passed, covering unrelated flags, UTF-8 and spaces, escaped commas/backslashes,
duplicate/missing values and the exact path-length boundary. Only the new
ordinary-user fixture worker was relocated and ad-hoc signed. This was not
protected signing, installation or provider admission.

The final [owned-image run](../../Tests/ProviderQualification/NTFS/native_volume_icon.py)
passed **48/48 checks** on macOS 27.2 (`26B5091g`), arm64, with macFUSE 5.4.0:

- Default and custom-icon read-only mounts preserved the complete image hash.
- The custom virtual root icon exactly matched the host NTFS asset.
- Offline `ntfscat` reads preserved the original root icon, root FinderInfo
  without explicit sets, four literal `._` companions and ordinary file data.
- Icon mutation attempts were refused. Ordinary create, hard-link, unlink and
  rename preserved bytes, named attributes, FinderInfo and resource-fork bytes,
  including offline verification.
- An explicit root FinderInfo set persisted the same forced custom-icon bit
  under both default and custom icons. Replacing icon bytes did not add this
  behavior; the existing shim already had it.
- All five mounts normally unmounted; all workers exited zero. No mounted
  fixture, surviving worker or physical-device operation remained.
- `NSWorkspace.icon(forFile:)` resolved the gray drive with the blue NTFS plaque.
  Its saved raster was visually inspected. This is host icon resolution, not a
  screenshot proving the Finder desktop on a physical drive.

| Final artifact | SHA-256 |
| --- | --- |
| Candidate worker | `b342114f37c3b99734a6bc12644bfb4dc5730697eceb22fe8b930b70abe6e413` |
| Unchanged libfuse | `e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655` |
| Final NTFS icon | `104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd` |
| Final raw qualification result | `26ea01d953534c5998f195904ec9218e99b53af0378b6661dce22a9bec59c0f9` |
| [Portable evidence](../../Tests/ProviderQualification/NTFS/Evidence/2026-09-27-volume-icon.json) | `92137fd7a12f6f19a234a0f8d6cc406b2e188c37e52a5b2094f12415c30ba6e0` |

The candidate is
`.build/volume-icon-candidate/candidate-t5hmtux_/payload/bin/ntfs-3g`.
The final fixture is `.build/provider-native-xattrs/fixture-volicon-m0e5qsi7/`;
its result and `workspace-volume-icon.png` are retained. The portable evidence
also preserves the first incorrect no-shim baseline assumption, the unchanged
worker's two failing icon-byte checks, and the first candidate pass with the
earlier icon asset. Those attempts are not relabeled as final-artifact passes.

This subset supports replacing macFUSE's existing host icon through the reviewed
adapter. Existing-volume writable admission, installed helper/launcher behavior,
physical desktop appearance and Windows compatibility remain separate gates.
The stock macFUSE icon shim still reserves the root icon path and modifies root
FinderInfo sets. Do not claim a transparent overlay or a fully reverse-engineered
current kernel backend.
