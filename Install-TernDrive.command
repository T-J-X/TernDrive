#!/bin/bash
set -euo pipefail

# Finder entry point. The signed installer handles authorization and reports the outcome.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec /bin/bash "$ROOT/scripts/install-local.sh" "$@"
