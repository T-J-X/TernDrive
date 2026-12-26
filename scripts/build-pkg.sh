#!/usr/bin/env bash
set -euo pipefail

# Prepare the complete personal package and its signed native installer.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec python3 -IB "$ROOT/scripts/pkg/protected_release.py" package "$@"
