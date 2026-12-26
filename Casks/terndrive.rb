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

  depends_on arch: :arm64
  depends_on macos: :golden_gate

  app "TernDrive.app"

  # The protected helper belongs to the signed installer and its maintenance flow.
  # A Cask upgrade or removal must never unregister it or erase protected state.
  caveats <<~EOS
    This Cask installs the app for discovery. Use the signed Install TernDrive
    app for protected helper setup. Do not replace an existing protected alias.
  EOS

  zap trash: [
    "~/Library/Caches/personal.macntfs.app",
    "~/Library/HTTPStorages/personal.macntfs.app",
    "~/Library/Preferences/personal.macntfs.app.plist",
    "~/Library/Saved Application State/personal.macntfs.app.savedState",
  ]
end
