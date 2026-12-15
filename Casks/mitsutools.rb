# MitsuTools の cask。リリースのたびに version と sha256 を、
# MitsuTools/scripts/release.sh（CI も同じ）が書き換える。
#
#   brew tap mitsuoka0423/tools https://github.com/mitsuoka0423/tools
#   brew trust --cask mitsuoka0423/tools/mitsutools
#   brew install --cask mitsutools
#   brew upgrade --cask mitsutools
cask "mitsutools" do
  version "1.20"
  sha256 "fe779e6b934f53cf26b818540a7607096708d1608045f5e6ac767b13de47e3a8"

  url "https://github.com/mitsuoka0423/tools/releases/download/mitsutools-v#{version}/MitsuTools-#{version}.zip"
  name "MitsuTools"
  desc "Menu bar toolbox for macOS"
  homepage "https://github.com/mitsuoka0423/tools"

  livecheck do
    url :url
    regex(/^mitsutools-v(\d+(?:\.\d+)+)$/i)
    strategy :github_releases
  end

  depends_on macos: :tahoe

  app "MitsuTools.app"

  zap trash: [
    "~/Library/Application Support/com.mitsuoka0423.MitsuTools",
    "~/Library/Caches/com.mitsuoka0423.MitsuTools",
    "~/Library/Preferences/com.mitsuoka0423.MitsuTools.plist",
  ]
end
