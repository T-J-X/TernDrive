#!/bin/bash
set -euo pipefail
umask 077
# Local preparation only. Publishing to a remote is a separate, authorized action.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec python3 -IB "$ROOT/scripts/pkg/prepare_update.py" "$@"
