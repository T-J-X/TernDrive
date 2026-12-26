cask "terndrive" do
  version "1.0.0,11"
  sha256 "4dcc665bfaa3da692177bad31e50ec4f3b8743e68dcf5d3a7d71cb23bb220f0d"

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
