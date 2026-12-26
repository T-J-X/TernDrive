# Message-bound XPC peer proof

Observed 26 September 2026 on macOS 27.0 (26A428), arm64 Mac16,8, Xcode 27.0 (27A5252f).

**PASS, bounded subset:** an ordinary-user launchd Mach service and ad-hoc-signed Objective-C Foundation peers enforce exact `identifier … and cdhash H"…"` requirements through public `NSXPCConnection.setCodeSigningRequirement` before activation. The SDK header declares the API from macOS 13. The peer interface has only a bounded nonce echo; it cannot perform disk operations or authorize privileged work.

Run from the repository:

```sh
python3 Tests/SigningProbe/run.py
```

| Case | Observed result |
| --- | --- |
| Expected client and service requirements | Authenticated nonce reply; exit 0 |
| Wrong client identifier | Rejected; exit 2 |
| Same client identifier, modified and re-signed code | Rejected; exit 2 |
| Wrong service identifier required by client | Rejected; exit 2 |
| Same service identifier, different code hash required by client | Rejected; exit 2 |

The script builds its own artifacts, stages them in a fresh OS temporary directory, registers a uniquely named **user** LaunchAgent, and boots out that specific service in `finally`. It never runs as root. JSON evidence is written to `.local/signing-probe/latest.json`. The ordinary-user setup is deliberately separate from the production helper's protected execution layout.

Initial attempts staged below this repository's Documents directory. launchd reported a running process but the listener never reached its first log or activated its endpoint; clients timed out. Moving only the staging location to the OS temporary directory let the same probe complete. This is a local deployment observation consistent with launchd lacking the GUI's protected-folder access, not a reason to disable TCC.

`security find-identity -v -p codesigning` initially reported zero valid signing identities. Exact ad-hoc code hashes are therefore a demonstrated **test** mechanism, not evidence of an accepted long-lived signing/deployment arrangement. These results do not qualify SMAppService registration, a root daemon, a protected app installation, scoped Authorization Services rights, update behavior, or physical-device execution. A rebuilt binary requires a newly pinned hash; trusting every ad-hoc program is prohibited.
