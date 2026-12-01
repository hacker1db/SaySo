cask "sayso@nightly" do
  version :latest
  sha256 :no_check

  url "https://github.com/hacker1db/SaySo/releases/download/nightly/Sayso-nightly.zip"
  name "SaySo Nightly"
  desc "Test builds of SaySo, the local push-to-talk dictation app"
  homepage "https://github.com/hacker1db/SaySo"

  depends_on arch: :arm64
  depends_on macos: :sequoia
  conflicts_with cask: "sayso"

  app "Sayso.app"

  uninstall quit: "dev.hacker1db.personal-dictation"

  zap trash: [
    "~/Library/Application Support/Sayso",
    "~/Library/Logs/Sayso.log",
    "~/Library/Preferences/dev.hacker1db.personal-dictation.plist",
  ]

  caveats <<~EOS
    This is a test build from the `nightly` prerelease, not a release. It replaces the stable
    `sayso` cask (same app and settings). Update it with:
      brew reinstall --cask sayso@nightly
    Go back to stable with:
      brew uninstall --cask sayso@nightly && brew install --cask sayso
    The release notes say which branch and commit it was built from:
      https://github.com/hacker1db/SaySo/releases/tag/nightly
  EOS
end
