cask "shedcraft" do
  version "0.2.0"
  sha256 "805f426022b4c1fb0f98a110def2c9474b14a1c88b241c1ef46d05cd6028e892"

  url "https://github.com/vrennat/shedcraft/releases/download/v#{version}/Shedcraft-#{version}.dmg"
  name "Shedcraft"
  desc "Offline practice player that splits songs into stems and loops any part"
  homepage "https://github.com/vrennat/shedcraft"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :tahoe
  depends_on arch: :arm64

  app "Shedcraft.app"

  zap trash: [
    "~/Library/Application Support/Shedcraft",
    "~/Library/Preferences/org.shedcraft.macos.plist",
  ]
end
