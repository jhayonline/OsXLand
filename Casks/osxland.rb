cask "osxland" do
  version "0.30.1"
  sha256 "9d7d32f3e977d77000472f477988046d4cb4344a94bd71151b2b1f8faa5f4359"

  url "https://github.com/jhayonline/OsXLand/releases/download/v#{version}/OsXLand.dmg"
  name "OsXLand"
  desc "Tiling window manager for macOS inspired by Hyprland"
  homepage "https://github.com/jhayonline/OsXLand"

  auto_updates true
  conflicts_with cask: "osxland@beta"
  depends_on macos: :ventura

  app "OsXLand.app"

  zap trash: [
    "~/Library/Application Support/OsXLand",
  ]

  caveats <<~EOS
    OsXLand requires Accessibility permission.
    Grant it in System Settings → Privacy & Security → Accessibility.
  EOS
end
