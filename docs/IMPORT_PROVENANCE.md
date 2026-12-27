# Source import provenance

The private GitHub import preserves the latest independently reconstructed Git review: it is not a fresh rewrite or an installed release.

| Source evidence | Exact value |
|---|---|
| Drive working snapshot | 20 October 2026 |
| Recovered files / bytes | 625 / 29,659,639 |
| Original inventory SHA-256 | `f3cda837c7e467afc4aecf4cf2e8ba318fafe01ee67fe95887ebb03c678d217b` |
| Baseline branch / commit | `baseline/drive-2026-10-20` · `b4f473ce1f791a505049f9394f856d29fd5d69a5` |
| Review branch / commit | `cloud/fixture-safety` · `bacf492b42f777df68aca4683ffec88f833ebb19` |
| Review Git tree | `e455967ae9a8783d0451910801c90611cc156463` |
| Review work | 41 additional commits; 606 portable tests passed, 1 Mac-only skipped |
| Product declaration | 1.0.0 build 11, macOS 27.0 arm64, Swift 6 |

The review bundle contained both named branches and a complete reconstructable history. Its checksummed ZIP, bundle, patch and evidence were retained privately. The recovered Git metadata originally had an unborn branch and partial checkpoint objects, not an upstream commit history. Those old partial objects remain separately preserved and are **not** imported as fabricated ancestry. The current review tree reconstructs exactly, and strict Git integrity and full baseline-to-review whitespace checks passed.

No build caches, installers or recovery images are deliberately included in the import. The original source history retains the intentionally tracked app branding variants and dated qualification records. Some historical fixture records contain local-machine paths or device identifiers; keep the repository private and perform an additional disclosure review before any wider publication. Automated all-reachable-object inspection found no credential-like private keys or known provider token patterns; review confirmed the apparent password/token constants were fixtures or identifiers. This is not a comprehensive security audit.

The signed repository import at `00c1544380ccd9ced1e8e7fac9d2994c5696394b` added landing-page documentation and diagrams to that review. The native app, fixture packages and test sources at that commit matched the review commit above. The 606-test result describes that earlier suite.

The subsequent native filesystem changes have a separate read-only fixture run. See [fixture validation](cloud-fixture-validation.md), [release and native gates](validation-plan.md), and [branding provenance](branding.md).
