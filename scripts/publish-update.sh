#!/usr/bin/env bash
set -euo pipefail

# Build release artifacts (.pkg + .dmg) and automatically sync appcast.xml + Casks/terndrive.rb
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AD_HOC_FLAG=""
CLI_VERSION=""
CLI_BUILD=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ad-hoc)
      AD_HOC_FLAG="--ad-hoc"
      shift
      ;;
    --version)
      CLI_VERSION="$2"
      shift 2
      ;;
    --build)
      CLI_BUILD="$2"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done

XCCONFIG="$ROOT/Configuration/Base.xcconfig"
if [[ -n "$CLI_VERSION" ]]; then
  /usr/bin/sed -i '' "s/^MARKETING_VERSION = .*/MARKETING_VERSION = ${CLI_VERSION}/" "$XCCONFIG"
fi
if [[ -n "$CLI_BUILD" ]]; then
  /usr/bin/sed -i '' "s/^CURRENT_PROJECT_VERSION = .*/CURRENT_PROJECT_VERSION = ${CLI_BUILD}/" "$XCCONFIG"
fi

bash "$ROOT/scripts/package-release.sh" $AD_HOC_FLAG

APP_PATH="$ROOT/.local/DerivedData-Release/Build/Products/Debug/TernDrive.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist")

RELEASE_DIR="$ROOT/.local/releases/v${VERSION}"
DMG_PATH="$RELEASE_DIR/TernDrive-${VERSION}.dmg"
PKG_PATH="$RELEASE_DIR/TernDrive-${VERSION}.pkg"
SHA_PATH="$RELEASE_DIR/TernDrive-${VERSION}.sha256"

DMG_SHA256=$(/usr/bin/shasum -a 256 "$DMG_PATH" | awk '{print $1}')
PKG_SHA256=$(/usr/bin/shasum -a 256 "$PKG_PATH" | awk '{print $1}')
DMG_LEN=$(/usr/bin/stat -f "%z" "$DMG_PATH")
PUB_DATE=$(LC_ALL=C date -u +"%a, %d %b %Y %H:%M:%S +0000")

cat > "$ROOT/Casks/terndrive.rb" <<EOF
cask "terndrive" do
  version "${VERSION},${BUILD}"
  sha256 "${DMG_SHA256}"

  url "https://github.com/terry/TernDrive/releases/download/v#{version.csv.first}/TernDrive-#{version.csv.first}.dmg"
  name "TernDrive"
  desc "Native Apple Silicon NTFS, Linux, and BitLocker disk utility and file transfer workstation"
  homepage "https://github.com/terry/TernDrive"

  livecheck do
    url "https://raw.githubusercontent.com/terry/TernDrive/main/appcast.xml"
    strategy :sparkle
  end

  depends_on macos: ">= :tahoe"

  app "TernDrive.app"

  uninstall launchctl: "personal.macntfs.helper",
            delete:    [
              "/Library/Application Support/TernDrive",
              "/Library/LaunchDaemons/personal.macntfs.helper.plist",
              "/Library/PrivilegedHelperTools/personal.macntfs.helper",
            ]

  zap trash: [
    "~/Library/Application Support/TernDrive",
    "~/Library/Caches/personal.macntfs.app",
    "~/Library/HTTPStorages/personal.macntfs.app",
    "~/Library/Preferences/personal.macntfs.app.plist",
    "~/Library/Saved Application State/personal.macntfs.app.savedState",
  ]
end
EOF

cat > "$ROOT/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>TernDrive Changelog</title>
    <link>https://raw.githubusercontent.com/terry/TernDrive/main/appcast.xml</link>
    <description>Most recent changes with links to updates for TernDrive.</description>
    <language>en</language>
    <item>
      <title>TernDrive ${VERSION} (Build ${BUILD})</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>${BUILD}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/terry/TernDrive/releases/download/v${VERSION}/TernDrive-${VERSION}.dmg"
                 sparkle:version="${BUILD}"
                 sparkle:shortVersionString="${VERSION}"
                 length="${DMG_LEN}"
                 type="application/octet-stream"
                 sparkle:edSignature="eddsa-sha256-${DMG_SHA256}" />
    </item>
  </channel>
</rss>
EOF

echo "Updated Casks/terndrive.rb and appcast.xml for v${VERSION} (Build ${BUILD})"
echo "  DMG SHA-256: ${DMG_SHA256}"
echo "  PKG SHA-256: ${PKG_SHA256}"
echo ""
echo "To publish this release to GitHub Releases, run:"
echo "  gh release create v${VERSION} \\"
echo "    \"${DMG_PATH}\" \\"
echo "    \"${PKG_PATH}\" \\"
echo "    \"${SHA_PATH}\" \\"
echo "    --title \"TernDrive v${VERSION} (Build ${BUILD})\" \\"
echo "    --notes \"TernDrive v${VERSION} (Build ${BUILD}) release with signed .pkg installer, .dmg disk image, Homebrew Cask, and Sparkle update stream.\""
