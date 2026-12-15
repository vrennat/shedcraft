cask "shedcraft" do
  version "0.1.0"
  sha256 "0a5e2d7b97a4c491cbb4d108c7c036f068b1a7e4efae09a67d0d38511be3b78f"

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
