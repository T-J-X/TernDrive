#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# TernDrive v1.0.0 — Double-Clickable Local Setup & Installation
# ==============================================================================

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# If help was requested, delegate directly without root prompt
for arg in "$@"; do
  if [[ "$arg" == "-h" || "$arg" == "--help" ]]; then
    "$DIR/scripts/install-local.sh" "$@"
    exit 0
  fi
done

echo "======================================================================"
echo "  TernDrive v1.0.0 — Local Personal Setup & Installation"
echo "======================================================================"
echo ""
echo "This installer will:"
echo "  1. Build TernDrive in Release configuration"
echo "  2. Strip Gatekeeper quarantine"
echo "  3. Stage /Applications/TernDrive.app"
echo "  4. Stage /Library/Application Support/TernDrive/TernDrive.app"
echo "  5. Install privileged helper to /Library/PrivilegedHelperTools"
echo "  6. Register and bootstrap the system launch daemon"
echo ""

if [[ "$EUID" -ne 0 ]]; then
  echo "Administrator privileges are required to configure system helper tools."
  echo "Please enter your macOS account password if prompted:"
  echo ""
  sudo "$DIR/scripts/install-local.sh" "$@"
else
  "$DIR/scripts/install-local.sh" "$@"
fi

EXIT_CODE=$?
echo ""
if [[ $EXIT_CODE -eq 0 ]]; then
  echo "Installation completed successfully."
else
  echo "Installation exited with status code $EXIT_CODE."
fi
echo ""
read -n 1 -s -r -p "Press any key to close this Terminal window..." || true
echo ""
exit $EXIT_CODE
