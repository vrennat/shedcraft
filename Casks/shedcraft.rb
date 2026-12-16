cask "shedcraft" do
  version "0.1.1"
  sha256 "7befb3ffb068d6fc237f69408ec584f4bdd7cffcc13ac3ee341b910869b28713"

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
