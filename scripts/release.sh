#!/bin/bash
# Build, notarize and publish a Developer ID release of Shedcraft, then update Casks/shedcraft.rb.
# Usage: scripts/release.sh <version>    (project.yml must already say <version> and be committed)
# Needs the Developer ID Application identity in the login keychain, a notarytool keychain
# profile (default hearsay-notary, override with SHED_NOTARY_PROFILE), and gh logged in.
set -euo pipefail

if [[ $# -ne 1 ]]; then echo "usage: $0 <version>" >&2; exit 2; fi
WANT="$1"
cd "$(dirname "$0")/.."
PROFILE="${SHED_NOTARY_PROFILE:-hearsay-notary}"
IDENTITY="${SHED_DEVELOPER_ID:-Developer ID Application: Tanner Vass (4Q8P5YMHPK)}"
TAG="v$WANT"
CASK="Casks/shedcraft.rb"
REPO="vrennat/shedcraft"

step() { echo; echo "==> $*"; }
die() { echo "error: $*" >&2; exit 1; }

step "Checking the tree, branch and version"
[[ -z "$(git status --porcelain)" ]] || die "working tree is dirty; commit first"
[[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || die "release from main, not $(git rev-parse --abbrev-ref HEAD)"
git fetch -q origin main
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "main is not origin/main; pull or push first"
HAVE="$(sed -n 's/^ *MARKETING_VERSION: *//p' project.yml | head -1 | tr -d '"[:space:]')"
[[ "$HAVE" == "$WANT" ]] || die "project.yml says $HAVE, not $WANT"
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then die "tag $TAG already exists"; fi
command -v gh >/dev/null || die "gh is not installed"
gh auth status >/dev/null 2>&1 || die "gh is not logged in"
security find-identity -v -p codesigning | grep -q "$IDENTITY" || die "no signing identity: $IDENTITY"
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || die "no notary profile $PROFILE"
[[ -f "$CASK" ]] || die "$CASK is missing"

[[ -d "${SHED_MEGA_PACKAGE:-}" ]] || die "Set SHED_MEGA_PACKAGE to the converted Mega.mlpackage or the Mega.mlmodelc from Shedcraft 0.1.1"
notes=(--generate-notes)
if [[ -f "docs/releases/$WANT.md" ]]; then
    notes=(--notes-file "docs/releases/$WANT.md")
fi

step "Packaging, signing and notarizing the disk image"
image=".build/distribution/Shedcraft.dmg"
if [[ -e "$image" ]]; then mv "$image" ".build/distribution/Shedcraft-previous-$(date +%s).dmg"; fi
SHED_DEVELOPER_ID="$IDENTITY" SHED_NOTARY_PROFILE="$PROFILE" scripts/package-dmg.sh
[[ -f "$image" ]] || die "no $image"

out=".build/release"
mkdir -p "$out"
dmg="$out/Shedcraft-$WANT.dmg"
cp "$image" "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
SHA="$(shasum -a 256 "$dmg" | awk '{print $1}')"
echo "sha256 $SHA"

step "Tagging $TAG and pushing the tag"
git tag -a "$TAG" -m "Shedcraft $WANT"
git push origin "$TAG"

step "Creating GitHub release $TAG"
gh release create "$TAG" "$dmg" --repo "$REPO" --title "Shedcraft $WANT" "${notes[@]}" --verify-tag

step "Updating $CASK"
sed -i '' -E "s/^  version \".*\"/  version \"$WANT\"/" "$CASK"
sed -i '' -E "s/^  sha256 .*/  sha256 \"$SHA\"/" "$CASK"
grep -q "version \"$WANT\"" "$CASK" || die "cask version rewrite failed"
grep -q "sha256 \"$SHA\"" "$CASK" || die "cask sha256 rewrite failed"

echo
echo "Released $TAG. Next: commit $CASK, copy it to Casks/shedcraft.rb in vrennat/homebrew-tap, commit and push the tap."
