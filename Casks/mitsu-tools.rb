# MitsuTools の cask。リリースのたびに version と sha256 を、
# MitsuTools/scripts/release.sh（CI も同じ）が書き換える。
#
#   brew tap mitsuoka0423/tools https://github.com/mitsuoka0423/tools
#   brew trust --cask mitsuoka0423/tools/mitsu-tools
#   brew install --cask mitsu-tools
#   brew upgrade --cask mitsu-tools
cask "mitsu-tools" do
  version "1.21"
  sha256 "554b893f57c5c022136484fbc5ce962e240da914243978e82320a9063bc6243f"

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
