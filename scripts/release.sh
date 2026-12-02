#!/bin/bash
# Release Mneme from a Mac that holds the Developer ID certificate and a notarytool profile:
# test, build, sign, notarize, staple, tag, publish the GitHub release and point the Homebrew cask at it.
#
#   scripts/release.sh 1.2.3
#
# Needs: docs/releases/v1.2.3.md (release notes), a clean main, `gh` logged in with push rights to
# Narqulie/mneme and Narqulie/homebrew-tap, and these (defaults shown):
#   SIGN_ID="Developer ID Application"   codesign identity, a unique name prefix or SHA-1
#   NOTARY_PROFILE=mneme-notary          from `xcrun notarytool store-credentials mneme-notary …`
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:?usage: scripts/release.sh 1.2.3}
TAG="v$VERSION"
NOTES="docs/releases/$TAG.md"
ZIP="dist/Mneme-$VERSION.zip"
export SIGN_ID=${SIGN_ID:-Developer ID Application}
NOTARY_PROFILE=${NOTARY_PROFILE:-mneme-notary}

[ -f "$NOTES" ] || { echo "missing $NOTES"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "commit or stash changes first"; exit 1; }
[ "$(git branch --show-current)" = main ] || { echo "release from main"; exit 1; }
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && { echo "$TAG already exists"; exit 1; }

swift test
VERSION=$VERSION scripts/bundle.sh

# Notarize the zip, staple the ticket to the app, then zip the stapled app for the release.
rm -f "$ZIP"
ditto -c -k --keepParent dist/Mneme.app "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple dist/Mneme.app
rm "$ZIP"
ditto -c -k --keepParent dist/Mneme.app "$ZIP"
spctl --assess --type execute --verbose dist/Mneme.app
SHA256=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)

git tag -a "$TAG" -m "Mneme $VERSION"
git push origin main "$TAG"
gh release create "$TAG" "$ZIP" --repo Narqulie/mneme --title "Mneme $VERSION" --notes-file "$NOTES"

# The cask lives in Narqulie/homebrew-tap; update its version and checksum in place.
CASK=repos/Narqulie/homebrew-tap/contents/Casks/mneme.rb
BLOB=$(gh api "$CASK" --jq .sha)
gh api "$CASK" --jq .content | base64 --decode \
  | sed -E "s/^  version \".*\"/  version \"$VERSION\"/; s/^  sha256 \".*\"/  sha256 \"$SHA256\"/" > dist/mneme.rb
gh api --method PUT "$CASK" -f message="mneme $VERSION" -f sha="$BLOB" \
  -f content="$(base64 < dist/mneme.rb | tr -d '\n')" --jq .commit.sha
echo "released $TAG"
