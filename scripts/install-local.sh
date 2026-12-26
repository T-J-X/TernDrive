#!/bin/bash
set -euo pipefail
umask 077

# Preserve the invoking user. No root shell, direct launchd edits or application replacement.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec python3 -IB "$ROOT/scripts/pkg/protected_release.py" setup "$@"
