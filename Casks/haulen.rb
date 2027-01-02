cask "haulen" do
  # Filled in by scripts/update-cask.sh once a release is published.
  version "0.2.0"
  sha256 "0117d5204dd61887d14e53d14e7c70b1d4d8f8d6cdd9daee3f23a339f4794ebb"

  url "https://github.com/dbarobin/haulen/releases/download/v#{version}/Haulen-#{version}.dmg"
  name "Haulen"
  desc "Download manager for files, torrents and web video"
  homepage "https://2040.ai/haulen"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on formula: "aria2"
  depends_on macos: :sonoma

  app "Haulen.app"

  uninstall quit: "io.github.dbarobin.haulen"

  zap trash: [
    "~/Library/Application Support/Haulen",
    "~/Library/Caches/io.github.dbarobin.haulen",
    "~/Library/HTTPStorages/io.github.dbarobin.haulen",
    "~/Library/Preferences/io.github.dbarobin.haulen.plist",
  ]

  caveats <<~EOS
    Haulen is not notarized by Apple. If macOS blocks the first launch, open
    System Settings > Privacy & Security and choose "Open Anyway".

    For web video, install yt-dlp and ffmpeg in Haulen > Settings > Engines, or:
      brew install yt-dlp ffmpeg deno
  EOS
end
