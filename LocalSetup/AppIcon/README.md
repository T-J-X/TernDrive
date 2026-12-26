# TernDrive application icons

The six variants were generated with the built-in `image_gen` tool from the user's supplied teal origami tern reference on 27 September 2026. Teal is the primary Finder/installer icon. Midnight, ice, copper, forest and purple are alternatives for the running app.

`generation.json` records every exact creative prompt and the original tool output paths. `provenance.json` records the retained workspace sources, 1024px masters, all ten macOS asset slots, hashes and previous-asset backup. Creative image edits were made by image_gen; `package.py` uses only native `sips` resizing to package the selected outputs. It preserves existing assets before replacement.

`inspect.swift` decodes images read-only to check 8-bit alpha and transparent padding. `validation.json` records the 16 packaged PNG checks, successful native `actool` compilation, ten AppIcon renditions in `Assets.car`, and four legacy ICNS fallback representations emitted by actool. Compilation artifacts and logs are in `.build/app-icon-validation`. These checks do not claim installation or Dock/Finder refresh on the protected installed app.

The Linux/NTFS filesystem volume icons are separate assets and were not modified.
