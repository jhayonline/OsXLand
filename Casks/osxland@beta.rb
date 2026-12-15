cask "osxland@beta" do
  version "0.30.0-beta.5"
  sha256 "d1ccf8bba0fdb0e5b07504c9d46e1e6667afbec5fc56a83895c089b7a30af32a"

  url "https://github.com/jhayonline/OsXLand/releases/download/v#{version}/OsXLand.dmg"
  name "OsXLand"
  desc "Tiling window manager for macOS inspired by Hyprland"
  homepage "https://github.com/jhayonline/OsXLand"

  auto_updates true
  conflicts_with cask: "osxland"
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
