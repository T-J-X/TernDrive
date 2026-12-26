#!/usr/bin/env bash
set -euo pipefail

# Build a Release app, complete protected package, native installer, DMG and checksums.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec python3 -IB "$ROOT/scripts/pkg/protected_release.py" release "$@"
