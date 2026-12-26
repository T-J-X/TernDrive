#!/usr/bin/env bash
set -euo pipefail

# Build TernDrive.app, TernDrive-<version>.pkg, TernDrive-<version>.dmg, and .sha256 manifest
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AD_HOC_FLAG=""
DERIVED_DATA="$ROOT/.local/DerivedData-Release"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ad-hoc)
      AD_HOC_FLAG="--ad-hoc"
      shift
      ;;
    --derived-data)
      DERIVED_DATA="$2"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done

mkdir -p "$ROOT/.local/release-evidence"
EVIDENCE_TMP="$(mktemp -d "$ROOT/.local/release-evidence/run.XXXXXX")/build-identity.json"
if [[ -n "$AD_HOC_FLAG" ]]; then
  python3 "$ROOT/LocalSetup/build.py" --ad-hoc --derived-data-path "$DERIVED_DATA" --evidence-path "$EVIDENCE_TMP"
else
  python3 "$ROOT/LocalSetup/build.py" --derived-data-path "$DERIVED_DATA" --evidence-path "$EVIDENCE_TMP"
fi

APP_PATH="$DERIVED_DATA/Build/Products/Debug/TernDrive.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist")

# Copy build identity evidence to canonical .local/build-identity-build-<BUILD>.json
cp -f "$EVIDENCE_TMP" "$ROOT/.local/build-identity-build-${BUILD}.json"
rm -rf "$(dirname "$EVIDENCE_TMP")"

RELEASE_DIR="$ROOT/.local/releases/v${VERSION}"
mkdir -p "$RELEASE_DIR"

bash "$ROOT/scripts/build-pkg.sh" "$APP_PATH" "$ROOT/.local/releases"

DMG_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/terndrive-dmg.XXXXXX")"
trap 'rm -rf "$DMG_STAGE"' EXIT

/usr/bin/ditto "$APP_PATH" "$DMG_STAGE/TernDrive.app"
cp "$RELEASE_DIR/TernDrive-${VERSION}.pkg" "$DMG_STAGE/TernDrive-${VERSION}.pkg"
ln -s /Applications "$DMG_STAGE/Applications"

DMG_OUT="$RELEASE_DIR/TernDrive-${VERSION}.dmg"
rm -f "$DMG_OUT"
/usr/bin/hdiutil create -volname "TernDrive ${VERSION}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_OUT"

SHA_OUT="$RELEASE_DIR/TernDrive-${VERSION}.sha256"
(
  cd "$RELEASE_DIR"
  /usr/bin/shasum -a 256 "TernDrive-${VERSION}.dmg" "TernDrive-${VERSION}.pkg" > "$SHA_OUT"
)

echo "Release artifacts generated in $RELEASE_DIR:"
cat "$SHA_OUT"
