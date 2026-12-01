cask "sayso@nightly" do
  version :latest
  sha256 :no_check

  url "https://github.com/hacker1db/SaySo/releases/download/nightly/Sayso-nightly.zip"
  name "SaySo Nightly"
  desc "Test builds of SaySo, the local push-to-talk dictation app"
  homepage "https://github.com/hacker1db/SaySo"

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "SaySo Nightly.app"

  uninstall quit: "dev.hacker1db.personal-dictation.nightly"

  zap trash: [
    "~/Library/Application Support/Sayso Nightly",
    "~/Library/Logs/Sayso Nightly.log",
    "~/Library/Preferences/dev.hacker1db.personal-dictation.nightly.plist",
  ]

  caveats <<~EOS
    This is a test build from the `nightly` prerelease, not a release. It installs as
    "SaySo Nightly" and runs side by side with the stable `sayso` cask: separate settings,
    model, permissions and log. Its shortcut is double-tap right ⌥ (backup ⌃⌥⇧Space), so
    it never answers the stable app's keys. It downloads its own copy of the model on first use.
    Update it with:
      brew reinstall --cask sayso@nightly
    The release notes say which branch and commit it was built from:
      https://github.com/hacker1db/SaySo/releases/tag/nightly
  EOS
end
