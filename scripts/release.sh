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

CASK=repos/Narqulie/homebrew-tap/contents/Casks/mneme.rb

# Everything that could stop the release is checked before anything is built or published.
[ -f "$NOTES" ] || { echo "missing $NOTES"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "commit or stash changes first"; exit 1; }
[ "$(git branch --show-current)" = main ] || { echo "release from main"; exit 1; }
git fetch -q origin
git merge-base --is-ancestor origin/main HEAD || { echo "main is behind origin/main; pull first"; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "gh is not logged in"; exit 1; }
gh api "$CASK" --jq .sha >/dev/null || { echo "cannot read the cask in Narqulie/homebrew-tap"; exit 1; }
REMOTE_TAG=$(git ls-remote --tags origin "refs/tags/$TAG^{}" | cut -f1)
[ -z "$REMOTE_TAG" ] || [ "$REMOTE_TAG" = "$(git rev-parse HEAD)" ] \
  || { echo "$TAG already exists on origin at another commit"; exit 1; }

if gh release view "$TAG" --repo Narqulie/mneme >/dev/null 2>&1; then
  # A run that stopped after publishing: take the released zip and finish the cask.
  echo "$TAG is already released; updating the cask only"
  rm -f "$ZIP"
  gh release download "$TAG" --repo Narqulie/mneme --pattern "Mneme-$VERSION.zip" --dir dist
else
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

  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git tag -a "$TAG" -m "Mneme $VERSION"
  git push --atomic origin main "$TAG"
  gh release create "$TAG" "$ZIP" --repo Narqulie/mneme --title "Mneme $VERSION" --notes-file "$NOTES"
fi
SHA256=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)

# The cask lives in Narqulie/homebrew-tap; update its version and checksum in place.
BLOB=$(gh api "$CASK" --jq .sha)
gh api "$CASK" --jq .content | base64 --decode > dist/mneme.old.rb
sed -E "s/^  version \".*\"/  version \"$VERSION\"/; s/^  sha256 \".*\"/  sha256 \"$SHA256\"/" dist/mneme.old.rb > dist/mneme.rb
grep -q "version \"$VERSION\"" dist/mneme.rb && grep -q "sha256 \"$SHA256\"" dist/mneme.rb \
  || { echo "the cask layout changed; update dist/mneme.rb by hand"; exit 1; }
if cmp -s dist/mneme.old.rb dist/mneme.rb; then
  echo "cask already points at $VERSION"
else
  gh api --method PUT "$CASK" -f message="mneme $VERSION" -f sha="$BLOB" \
    -f content="$(base64 < dist/mneme.rb | tr -d '\n')" --jq .commit.sha
fi
echo "released $TAG"
