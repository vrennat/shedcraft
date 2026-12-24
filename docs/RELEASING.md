# Releasing Shedcraft

A release is a Developer ID signed, notarized and stapled `Shedcraft.dmg` attached to a GitHub
release on `vrennat/shedcraft`, plus a Homebrew cask in `vrennat/homebrew-tap`.

## One-time setup

- The `Developer ID Application` identity in the login keychain (Xcode > Settings > Accounts).
- A notarytool profile. `scripts/release.sh` uses `hearsay-notary` unless `SHED_NOTARY_PROFILE` is set.
  Check it with `xcrun notarytool history --keychain-profile hearsay-notary`.
- `gh auth status` logged in with push access to both repositories.

## Prepare Auto locally

Use the isolated conversion environment and pinned versions in
`scripts/convert-mega.py`. Keep the resulting files outside Git.
The package script checks the manifest, graph and weights before invoking
Core ML. Only the compiled Mega model is added to the application.
The other weights are separate downloads.

```sh
python3 -I scripts/convert-mega.py /absolute/path/to/empty-directory
export SHED_MEGA_PACKAGE=/absolute/path/to/empty-directory/Mega.mlpackage
```

If the model hasn't changed since the last release, you can skip the conversion
and use the compiled model from a released app. The package script accepts only
the exact files that shipped in 0.1.1.

```sh
export SHED_MEGA_PACKAGE=/Applications/Shedcraft.app/Contents/Resources/Mega.mlmodelc
```

Then build a local image.

```sh
env -u SHED_DEVELOPER_ID -u SHED_NOTARY_PROFILE scripts/package-dmg.sh
```

Verify the local image before publication. On a test Mac with the Standard
archive cached, mount the image and set `SHED_RELEASE_APP` to the mounted
Shedcraft.app and `SHED_RELEASE_AUDIO` to an instrument mix in WAV format.
Run `swift test -c release --filter releaseAutomaticSections`. This reads
the packaged model and registry, exercises separation and section edits,
and renders a saved loop. Use only the signed, notarized image for distribution.

## Each release

1. Everything lands on `main` through a pull request. The script refuses to run from any other branch,
   or if `main` is not `origin/main`.
2. Set `MARKETING_VERSION` and increment `CURRENT_PROJECT_VERSION` in `project.yml`.
   Run `xcodegen generate`. Include release notes in `docs/releases/<version>.md`.
   The script uses these when present, with generated notes as a fallback.
3. Regenerate the notices if the model registry or credits changed:
   `scripts/generate-notices.sh > ThirdPartyNotices.md`.
4. With `SHED_MEGA_PACKAGE` still exported, `scripts/release.sh <version>` builds, signs, notarizes and staples the app and the image, tags
   `v<version>`, creates the GitHub release with `Shedcraft-<version>.dmg`, and writes `version` and
   `sha256` into `Casks/shedcraft.rb`.
5. Commit `Casks/shedcraft.rb`, copy it to `Casks/shedcraft.rb` in `vrennat/homebrew-tap`, commit and push.
6. Check on a Mac that has never run the app: `brew install --cask vrennat/tap/shedcraft`, and a download
   of the DMG from the release page in a browser (so it carries the quarantine flag). Gatekeeper must open
   it without a warning.

There is no self-updater. **Shedcraft > Check for Updates…** asks the GitHub releases API when the user
chooses it (never at launch) and opens the release page if a newer tag exists. People otherwise update with
`brew upgrade --cask shedcraft` or by downloading the next release.
