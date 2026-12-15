# Releasing Shedcraft

A release is a Developer ID signed, notarized and stapled `Shedcraft.dmg` attached to a GitHub
release on `vrennat/shedcraft`, plus a Homebrew cask in `vrennat/homebrew-tap`.

## One-time setup

- The `Developer ID Application` identity in the login keychain (Xcode > Settings > Accounts).
- A notarytool profile. `scripts/release.sh` uses `hearsay-notary` unless `SHED_NOTARY_PROFILE` is set.
  Check it with `xcrun notarytool history --keychain-profile hearsay-notary`.
- `gh auth status` logged in with push access to both repositories.

## Each release

1. Everything lands on `main` through a pull request. The script refuses to run from any other branch,
   or if `main` is not `origin/main`.
2. Bump `MARKETING_VERSION` in `project.yml`, regenerate with `xcodegen generate`, commit and merge.
3. Regenerate the notices if the model registry or credits changed:
   `scripts/generate-notices.sh > ThirdPartyNotices.md`.
4. `scripts/release.sh <version>` builds, signs, notarizes and staples the app and the image, tags
   `v<version>`, creates the GitHub release with `Shedcraft-<version>.dmg`, and writes `version` and
   `sha256` into `Casks/shedcraft.rb`.
5. Commit `Casks/shedcraft.rb`, copy it to `Casks/shedcraft.rb` in `vrennat/homebrew-tap`, commit and push.
6. Check on a Mac that has never run the app: `brew install --cask vrennat/tap/shedcraft`, and a download
   of the DMG from the release page in a browser (so it carries the quarantine flag). Gatekeeper must open
   it without a warning.

There is no self-updater. **Shedcraft > Check for Updates…** asks the GitHub releases API when the user
chooses it (never at launch) and opens the release page if a newer tag exists. People otherwise update with
`brew upgrade --cask shedcraft` or by downloading the next release.
