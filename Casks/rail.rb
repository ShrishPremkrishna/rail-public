cask "rail" do
  arch arm: "Apple-Silicon", intel: "Intel"

  version "0.2.0"
  sha256 arm:   "4e816a853f1d9962c387fb0d1787b5b06a9f29fd7537bb395da41ab5a41e7c09",
         intel: "975034030e6caf278199ca86c8c212f68f7a9222045fe3e6e35608fbc5cb32ad"

  url "https://github.com/ShrishPremkrishna/rail/releases/download/v#{version}/Rail-#{arch}.zip"
  name "Rail"
  desc "Edit videos by telling Claude Code or Codex what you want"
  homepage "https://github.com/ShrishPremkrishna/rail"

  depends_on macos: :sonoma

  app "Rail.app"
  binary "#{appdir}/Rail.app/Contents/Resources/rail-headless/rail"

  zap trash: [
    "~/Library/Application Support/Rail",
    "~/Library/Caches/io.shrish.rail",
    "~/Library/HTTPStorages/io.shrish.rail",
    "~/Library/Preferences/io.shrish.rail.plist",
    "~/Library/Saved Application State/io.shrish.rail.savedState",
  ]
end
