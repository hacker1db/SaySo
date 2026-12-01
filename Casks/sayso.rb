cask "sayso" do
  version "0.2.3"
  sha256 "15b0b3fe575a71f96730b9521cba508318c08fb1ddb9008feedcfe2ead9a1598"

  url "https://github.com/hacker1db/SaySo/releases/download/v#{version}/Sayso-v#{version}.zip"
  name "SaySo"
  desc "Local, private push-to-talk dictation in the menu bar"
  homepage "https://github.com/hacker1db/SaySo"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :sequoia
  conflicts_with cask: "sayso@nightly"

  app "Sayso.app"

  uninstall quit: "dev.hacker1db.personal-dictation"

  zap trash: [
    "~/Library/Application Support/Sayso",
    "~/Library/Logs/Sayso.log",
    "~/Library/Preferences/dev.hacker1db.personal-dictation.plist",
  ]

  caveats <<~EOS
    SaySo downloads its local Phonon-2 speech model (about 330 MB) on first use,
    then prepares it for the Neural Engine (a few minutes, once).
    Grant Microphone and Accessibility access when prompted.
    Verify a release download with cosign:
      cosign verify-blob --bundle Sayso-v#{version}.zip.sigstore.json \\
        --certificate-identity-regexp '^https://github.com/hacker1db/SaySo/' \\
        --certificate-oidc-issuer https://token.actions.githubusercontent.com Sayso-v#{version}.zip
  EOS
end
