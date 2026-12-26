#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# TernDrive Local Personal Installation & Privileged Helper Setup
# Builds Release binary, strips quarantine, stages application, installs helper,
# and bootstraps the system LaunchDaemon without requiring a paid Developer ID.
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Check for help flag first so it runs without requiring root privileges
for arg in "$@"; do
  if [[ "$arg" == "-h" || "$arg" == "--help" ]]; then
    echo "Usage: $0 [--ad-hoc] [--cert <sha1>] [--derived-data <path>] [--skip-build] [--dry-run]"
    echo ""
    echo "Options:"
    echo "  --ad-hoc              Use ad-hoc signing (default if cert not in keychain)"
    echo "  --cert <sha1>         Specify personal signing certificate SHA-1"
    echo "  --derived-data <path> Custom DerivedData build path"
    echo "  --skip-build          Skip xcodebuild and stage existing built artifact"
    echo "  --dry-run             Simulate installation without modifying system directories"
    exit 0
  fi
done

CERT_FINGERPRINT="7294EFC385DC50FEABBD01A0253D99339B167F76"
FORCE_AD_HOC=false
SKIP_BUILD=false
DRY_RUN=false
DERIVED_DATA="$ROOT/.local/DerivedData-Release"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ad-hoc)
      FORCE_AD_HOC=true
      shift
      ;;
    --cert)
      CERT_FINGERPRINT="$2"
      shift 2
      ;;
    --derived-data)
      DERIVED_DATA="$2"
      shift 2
      ;;
    --skip-build)
      SKIP_BUILD=true
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

# Ensure root privileges for system staging and daemon registration (unless dry-run)
if [[ "$DRY_RUN" == false && "$EUID" -ne 0 ]]; then
  echo "TernDrive local installation requires administrator (sudo) privileges."
  echo "Re-executing with sudo..."
  exec sudo "$0" "$@"
fi

BUILD_USER="${SUDO_USER:-$(id -un)}"

# Check for personal code-signing certificate in keychain
HAS_CERT=false
if [[ "$FORCE_AD_HOC" == false ]]; then
  if security find-certificate -a -Z 2>/dev/null | grep -qi "$CERT_FINGERPRINT"; then
    HAS_CERT=true
  elif [[ -n "${BUILD_USER}" && "${BUILD_USER}" != "root" ]]; then
    USER_HOME=$(eval echo "~$BUILD_USER")
    PERSONAL_KC="$USER_HOME/Library/Keychains/MacNTFS-Personal.keychain-db"
    if [[ -f "$PERSONAL_KC" ]]; then
      if security find-certificate -a -Z "$PERSONAL_KC" 2>/dev/null | grep -qi "$CERT_FINGERPRINT"; then
        HAS_CERT=true
      fi
    fi
  fi
fi

if [[ "$HAS_CERT" == true ]]; then
  echo "Using personal code-signing certificate: $CERT_FINGERPRINT"
else
  if [[ "$FORCE_AD_HOC" == true ]]; then
    echo "Ad-hoc code signing requested (--ad-hoc)."
  else
    echo "Personal signing certificate ($CERT_FINGERPRINT) not found in keychain."
    echo "Falling back to local ad-hoc code signing..."
  fi
fi

# Build TernDrive in Release configuration if not skipped
if [[ "$SKIP_BUILD" == false ]]; then
  echo "Building TernDrive (Release configuration)..."
  BUILD_ARGS=(
    -project "$ROOT/MacNTFS.xcodeproj"
    -scheme "Mac NTFS"
    -configuration Release
    -destination "platform=macOS"
    -derivedDataPath "$DERIVED_DATA"
  )

  if [[ "$HAS_CERT" == true ]]; then
    XCCONFIG="$ROOT/.local/helper-signing/LocalSigning.xcconfig"
    if [[ -f "$XCCONFIG" ]]; then
      BUILD_ARGS+=("-xcconfig" "$XCCONFIG")
    else
      BUILD_ARGS+=("CODE_SIGN_STYLE=Manual" "CODE_SIGN_IDENTITY=$CERT_FINGERPRINT")
    fi
  else
    BUILD_ARGS+=("CODE_SIGN_STYLE=Manual" "CODE_SIGN_IDENTITY=-")
  fi

  # Execute build as the invoking user when run via sudo, preserving keychain access and caches
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    sudo -u "$SUDO_USER" env PATH="$PATH" /usr/bin/xcodebuild "${BUILD_ARGS[@]}" build
  else
    /usr/bin/xcodebuild "${BUILD_ARGS[@]}" build
  fi
fi

BUILT_APP="$DERIVED_DATA/Build/Products/Release/TernDrive.app"
if [[ ! -d "$BUILT_APP" ]]; then
  if [[ -d "$DERIVED_DATA/Build/Products/Debug/TernDrive.app" ]]; then
    BUILT_APP="$DERIVED_DATA/Build/Products/Debug/TernDrive.app"
  else
    echo "Error: Built TernDrive.app not found at $BUILT_APP" >&2
    exit 1
  fi
fi

HELPER_SRC="$BUILT_APP/Contents/Library/HelperTools/MacNTFSHelper"
if [[ ! -f "$HELPER_SRC" ]]; then
  echo "Error: Bundled helper executable not found at $HELPER_SRC" >&2
  exit 1
fi

if [[ "$DRY_RUN" == true ]]; then
  echo "[Dry-Run] Would stage: $BUILT_APP -> /Library/Application Support/TernDrive/TernDrive.app (root:wheel, go-w)"
  echo "[Dry-Run] Would stage: $BUILT_APP -> /Applications/TernDrive.app"
  echo "[Dry-Run] Would strip quarantine via xattr -cr"
  echo "[Dry-Run] Would install helper: $HELPER_SRC -> /Library/PrivilegedHelperTools/personal.macntfs.helper (0755 root:wheel)"
  echo "[Dry-Run] Would install plist: Configuration/personal.macntfs.helper.plist -> /Library/LaunchDaemons/personal.macntfs.helper.plist (0644 root:wheel)"
  echo "[Dry-Run] Would run: launchctl bootout system/personal.macntfs.helper"
  echo "[Dry-Run] Would run: launchctl bootstrap system /Library/LaunchDaemons/personal.macntfs.helper.plist"
  echo "[Dry-Run] Simulation complete."
  exit 0
fi

echo "Staging application and privileged helper..."

# 1. Stage /Library/Application Support/TernDrive/TernDrive.app
PROTECTED_DIR="/Library/Application Support/TernDrive"
mkdir -p "$PROTECTED_DIR"
rm -rf "$PROTECTED_DIR/TernDrive.app"
/usr/bin/ditto "$BUILT_APP" "$PROTECTED_DIR/TernDrive.app"
/usr/sbin/chown -R root:wheel "$PROTECTED_DIR"
/bin/chmod -R go-w "$PROTECTED_DIR/TernDrive.app"
/usr/bin/xattr -cr "$PROTECTED_DIR/TernDrive.app"

# 2. Stage /Applications/TernDrive.app
rm -rf "/Applications/TernDrive.app"
/usr/bin/ditto "$BUILT_APP" "/Applications/TernDrive.app"
/usr/bin/xattr -cr "/Applications/TernDrive.app"

# 3. Install privileged helper to /Library/PrivilegedHelperTools
mkdir -p "/Library/PrivilegedHelperTools"
cp -f "$HELPER_SRC" "/Library/PrivilegedHelperTools/personal.macntfs.helper"
/usr/sbin/chown root:wheel "/Library/PrivilegedHelperTools/personal.macntfs.helper"
/bin/chmod 0755 "/Library/PrivilegedHelperTools/personal.macntfs.helper"
/usr/bin/xattr -cr "/Library/PrivilegedHelperTools/personal.macntfs.helper" 2>/dev/null || true

# 4. Install LaunchDaemon plist to /Library/LaunchDaemons
mkdir -p "/Library/LaunchDaemons"
cp -f "$ROOT/Configuration/personal.macntfs.helper.plist" "/Library/LaunchDaemons/personal.macntfs.helper.plist"
/usr/sbin/chown root:wheel "/Library/LaunchDaemons/personal.macntfs.helper.plist"
/bin/chmod 0644 "/Library/LaunchDaemons/personal.macntfs.helper.plist"

# 5. Bootstrap LaunchDaemon into system domain
echo "Registering helper with system launchd..."
/bin/launchctl bootout system/personal.macntfs.helper 2>/dev/null || true
if /bin/launchctl bootstrap system /Library/LaunchDaemons/personal.macntfs.helper.plist 2>/dev/null; then
  echo "Helper daemon bootstrapped successfully."
else
  /bin/launchctl enable system/personal.macntfs.helper 2>/dev/null || true
  /bin/launchctl bootstrap system /Library/LaunchDaemons/personal.macntfs.helper.plist 2>/dev/null || true
fi

echo ""
echo "======================================================================"
echo "  TernDrive v1.0.0 Local Installation Complete"
echo "======================================================================"
echo "  Application:       /Applications/TernDrive.app"
echo "  Protected App:     /Library/Application Support/TernDrive/TernDrive.app"
echo "  Privileged Helper: /Library/PrivilegedHelperTools/personal.macntfs.helper"
echo "  LaunchDaemon:      /Library/LaunchDaemons/personal.macntfs.helper.plist"
echo ""
echo "  To launch TernDrive:"
echo "    open /Applications/TernDrive.app"
echo "======================================================================"
