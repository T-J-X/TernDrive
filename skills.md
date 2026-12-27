# TernDrive skills and verification

Start with [AGENTS.md](AGENTS.md) and the [execution tracker](docs/execution-tracker.md). The seven project guides below are checked into this repository. Read the relevant files directly. Combine safety and provider guidance for disk work, and both interface guides for UI changes.

| Project skill | Use it to check |
| --- | --- |
| [Disk safety](.agents/skills/mac-ntfs-disk-safety/SKILL.md) | Discovery and APFS ancestry, generation changes, scope, cancellation, mount and eject eligibility |
| [Filesystem providers](.agents/skills/mac-ntfs-filesystem-provider/SKILL.md) | Native parsers, provider manifests, qualification, read-only fallbacks and NTFS health |
| [Helper security](.agents/skills/mac-ntfs-helper-security/SKILL.md) | Authenticated XPC, authorization, operation receipts and protected setup |
| [Transfer integrity](.agents/skills/mac-ntfs-transfer-integrity/SKILL.md) | Mount binding, Windows names, conflicts, revalidation, digests and incomplete outputs |
| [UI design system](.agents/skills/terndrive-ui-design-system/SKILL.md) | Shared controls, contrast, layout limits and accessibility |
| [Product polish](.agents/skills/terndrive-product-polish/SKILL.md) | Consistent state across the workspace, menus, device actions and transfers |
| [Release packaging](.agents/skills/terndrive-release-packaging/SKILL.md) | Finder setup plans, package integrity, local signing prerequisites and update metadata |

## Where to work

Under [MacNTFSCore sources](Packages/MacNTFSCore/Sources/), use `DiskDiscovery` for observed facts and bounded boot inspection, `DiskDomain` for identity and policy, `FilesystemProviders/NTFS/SwiftNTFSEngine.swift` for supplied MFT records and `HelperRuntime` for privileged admission. Keep ordinary-user operations in `TransferKit`, `RecoveryKit`, `BootMediaKit` and `DriveHealth`. Pair changes with the corresponding [package tests](Packages/MacNTFSCore/Tests/) and [presentation tests](Tests/AppPresentationTests/).

## Tools and evidence

- For portable work, check `git --version`, `python3 --version` and `swift --version`. Use the [isolated Linux runner](docs/cloud-fixture-validation.md#run-isolated-linux-checks) with an explicit fresh report directory. Review new tests for simulated I/O before adding them to the read-only selection. A bare package test can include image writes.
- On an authorized Mac check `xcodebuild -version` and `xcrun --sdk macosx --show-sdk-version`. Use the [isolated scheme and fixture commands](docs/cloud-fixture-validation.md#repeat-on-an-authorized-mac). Use separate derived data and result paths for each run. Keep UI, installed helper, provider, owned image and device evidence separate.
- The repository requires no external MCP server or agent installer. The private GitHub connector can check signed refs. Drive is the historical source and private Library holds review packages when those connectors are authorized. None supplies Xcode, macOS device observations or the owner's signing key. Keep working from a verified local checkpoint if a connector is unavailable, and record which comparisons remain pending.
- Use the [role map](docs/implementation-roadmap.md#parallel-ownership). Historical `.codex/agents/tern-polish-*.toml` presets describe the polish workflow. They do not establish current model access, available agent slots or authority to change an installation.
