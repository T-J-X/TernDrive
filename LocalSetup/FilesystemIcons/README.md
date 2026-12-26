# Filesystem icon artwork

The app draws filesystem plaques from `FilesystemIconArtwork.swift`. Labels are
selected from the discovered `FilesystemKind`, never from a drive name. Unknown
filesystems and devices with multiple volumes retain a generic drive symbol.
Plaques identify the filesystem; they do not claim write support or safe removal.

The NTFS `.icns` asset is generated from the same vector view. Regenerate it as
the ordinary user from the repository root:

```sh
mkdir -p .build/filesystem-badges
xcrun swiftc -swift-version 6 -strict-concurrency=complete -parse-as-library \
  App/Features/Devices/FilesystemIconArtwork.swift \
  LocalSetup/FilesystemIcons/generate.swift \
  -o .build/filesystem-badges/generate
.build/filesystem-badges/generate .build/filesystem-badges/artwork
iconutil -c icns .build/filesystem-badges/artwork/NTFS.iconset \
  -o App/Resources/FilesystemIcons/NTFS.icns
```

The generator also creates a light/dark contact sheet in that scratch directory.
Its ten icon representations cover 16–512 points at 1× and 2×. The small app
icons use native vector/text rendering rather than downsampling this `.icns`.

The presence of the host-side `.icns` does not enable desktop icons. A future
qualified macFUSE preset can refer to a fixed protected copy through `volicon`;
it must account for that module's virtual root `.VolumeIcon.icns` and FinderInfo
semantics. No code here writes an icon or metadata onto attached media.
