# MitsuTools の cask。リリースのたびに version と sha256 を、
# MitsuTools/scripts/release.sh（CI も同じ）が書き換える。
#
#   brew tap mitsuoka0423/tools https://github.com/mitsuoka0423/tools
#   brew trust --cask mitsuoka0423/tools/mitsu-tools
#   brew install --cask mitsu-tools
#   brew upgrade --cask mitsu-tools
cask "mitsu-tools" do
  version "1.24"
  sha256 "a89a432a1726de67563fe15ed7503d95002ece066dd0396250482b68abd76857"

  url "https://github.com/mitsuoka0423/tools/releases/download/mitsutools-v#{version}/MitsuTools-#{version}.zip"
  name "MitsuTools"
  desc "Menu bar toolbox for macOS"
  homepage "https://github.com/mitsuoka0423/tools"

  livecheck do
    url :url
    regex(/^mitsutools-v(\d+(?:\.\d+)+)$/i)
    strategy :github_releases
  end

  depends_on macos: :golden_gate

  app "MitsuTools.app"

  zap trash: [
    "~/Library/Application Support/com.mitsuoka0423.MitsuTools",
    "~/Library/Caches/com.mitsuoka0423.MitsuTools",
    "~/Library/Preferences/com.mitsuoka0423.MitsuTools.plist",
  ]
end
