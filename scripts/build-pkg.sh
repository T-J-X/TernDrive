#!/usr/bin/env bash
set -euo pipefail

# Build a complete macOS distribution installer package (.pkg) for TernDrive using pkgbuild + productbuild
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH="${1:-$ROOT/.build/xcode/Build/Products/Debug/TernDrive.app}"
OUTPUT_DIR="${2:-$ROOT/.local/releases}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "Error: App bundle not found at $APP_PATH" >&2
  exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist")

mkdir -p "$OUTPUT_DIR/v${VERSION}"
PKG_OUT="$OUTPUT_DIR/v${VERSION}/TernDrive-${VERSION}.pkg"

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/terndrive-pkg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

PAYLOAD_DIR="$STAGE_DIR/payload"
SCRIPTS_DIR="$STAGE_DIR/scripts"
mkdir -p "$PAYLOAD_DIR/Library/Application Support/TernDrive/Providers" "$SCRIPTS_DIR"

/usr/bin/ditto "$APP_PATH" "$PAYLOAD_DIR/Library/Application Support/TernDrive/TernDrive.app"

# Copy repository postinstall script into staging scripts directory
if [[ -f "$ROOT/scripts/pkg/postinstall" ]]; then
  cp "$ROOT/scripts/pkg/postinstall" "$SCRIPTS_DIR/postinstall"
else
  cat > "$SCRIPTS_DIR/postinstall" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
chmod -R go-w "/Library/Application Support/TernDrive/TernDrive.app" || true
ln -sfn "/Library/Application Support/TernDrive/TernDrive.app" "/Applications/TernDrive.app" || true
exit 0
EOF
fi
chmod 0755 "$SCRIPTS_DIR/postinstall"

COMPONENT_PLIST="$STAGE_DIR/components.plist"
cat > "$COMPONENT_PLIST" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
  <dict>
    <key>BundleHasStrictIdentifier</key>
    <true/>
    <key>BundleIsRelocatable</key>
    <false/>
    <key>BundleIsVersionChecked</key>
    <false/>
    <key>BundleOverwriteAction</key>
    <string>upgrade</string>
    <key>RootRelativeBundlePath</key>
    <string>Library/Application Support/TernDrive/TernDrive.app</string>
  </dict>
</array>
</plist>
EOF

COMPONENT_PKG="$STAGE_DIR/TernDrive-component.pkg"
/usr/bin/pkgbuild \
  --root "$PAYLOAD_DIR" \
  --component-plist "$COMPONENT_PLIST" \
  --scripts "$SCRIPTS_DIR" \
  --identifier "personal.macntfs.installer.component" \
  --version "${VERSION}.${BUILD}" \
  --ownership recommended \
  "$COMPONENT_PKG"

DISTRIBUTION_XML="$STAGE_DIR/Distribution.xml"
cat > "$DISTRIBUTION_XML" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>TernDrive ${VERSION} (Build ${BUILD})</title>
    <organization>personal.macntfs</organization>
    <domains enable_Anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <options customize="never" require-scripts="true" rootVolumeOnly="true" hostArchitectures="arm64"/>
    <choices-outline>
        <line choice="default">
            <line choice="personal.macntfs.installer.component"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="personal.macntfs.installer.component" visible="false">
        <pkg-ref id="personal.macntfs.installer.component"/>
    </choice>
    <pkg-ref id="personal.macntfs.installer.component" version="${VERSION}.${BUILD}" onConclusion="none">TernDrive-component.pkg</pkg-ref>
</installer-gui-script>
EOF

rm -f "$PKG_OUT"
/usr/bin/productbuild \
  --distribution "$DISTRIBUTION_XML" \
  --package-path "$STAGE_DIR" \
  --identifier "personal.macntfs.installer.pkg" \
  --version "${VERSION}.${BUILD}" \
  "$PKG_OUT"

echo "Built PKG: $PKG_OUT"
