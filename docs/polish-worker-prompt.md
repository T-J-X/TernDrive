# Start the TernDrive polish implementation chat

Work in `/Users/terry/Documents/ChatGPT/Mac NTFS` as the sole source integration owner for the first polish slice. Use **GPT-6.1 Sol / Ultra / Fast** and verify actual runtime metadata.

Read `AGENTS.md`, `handover.md`, `docs/polish-handover.md`, `skills.md` and `docs/polish-workboard.md`; apply `terndrive-product-polish` and the relevant Swift/disk-safety guidance. Begin implementing **P0-SELECT**, not another architecture-only plan.

Investigate `App/Composition/AppSession.swift` (`reviewSelectedDevice`), `HelperOperations.swift`, `App/Features/Devices/DeviceDetailView.swift` and the existing fixture tests. Source review found that the sidebar action currently changes only the workspace page and can leave an old helper target selected. Verify that trigger, then resolve the user's selected whole device through the fresh authoritative helper catalog using the existing typed identity/topology machinery. Do not translate an advisory attachment UUID into helper authority. Refuse ambiguous/stale/protected mappings, clear prior review/selection, and require explicit confirmation of the correct helper-generated plan. Use the same complete admission rule for the detail button and command/menu entry.

Own those composition/device files and the focused UI/policy tests necessary for this slice; agree on any new shared contract before delegating edits. Add deterministic A→B, stale/replaced, protected/ambiguous and busy/helper-unavailable coverage proportional to the actual fix. Use explicit fixture arguments, a new `.build/polish-selection-*` directory, and meaningful focused tests plus an unsigned app build. No provider pin, installed bytes, registration, keychain or physical-media action is needed for this slice.

Write `docs/polish-worker-report.md` with the demonstrated cause, final behavior, files, actual checks and open limits; leave the workboard to the orchestration chat. Preserve all untracked work. No commit/publication, broad cleanup, arbitrary disk tools or historical format diagnostics. Complete this concrete slice before expanding to P0-READY.
