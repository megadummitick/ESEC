#!/bin/zsh
# Publishes an ESEC release on GitHub. Installed copies of ESEC find it and offer to update.
#
#   1. Put the new version number in VERSION (e.g. 1.0.1) and commit everything.
#   2. ./release.sh "What changed, in a sentence or a few markdown bullet points"
#
# Add --dry-run to build the files in build/dist without publishing anything.
# Needs the GitHub CLI (gh, logged in) and the update signing key at ~/.esec/update-signing-key
# (or set ESEC_SIGNING_KEY). The key never goes into the repository.
set -e
cd "$(dirname "$0")"

DRY_RUN=0
if [[ "$1" == "--dry-run" ]]; then DRY_RUN=1; shift; fi

VERSION=$(cat VERSION)
TAG="v$VERSION"
NOTES="$1"
KEY="${ESEC_SIGNING_KEY:-$HOME/.esec/update-signing-key}"
REPO="megadummitick/ESEC"
DIST=build/dist
DMG="$DIST/ESEC-$VERSION.dmg"

[[ -n "$NOTES" ]] || { echo "Usage: ./release.sh [--dry-run] \"release notes\""; exit 1; }
[[ -f "$KEY" ]] || { echo "No update signing key at $KEY"; exit 1; }

if (( ! DRY_RUN )); then
  [[ -z "$(git status --porcelain)" ]] || { echo "Commit your changes first."; exit 1; }
  if gh release view "$TAG" --repo "$REPO" > /dev/null 2>&1; then
    echo "$TAG is already released. Put a higher version in VERSION."; exit 1
  fi
fi

# 1. Build.
./build.sh

# 2. The update: a zip of the app, signed with the private key.
rm -rf "$DIST" && mkdir -p "$DIST"
ditto -c -k --keepParent build/ESEC.app "$DIST/ESEC.zip"
SIGNATURE=$(swift Tools/update-signing.swift sign "$KEY" "$DIST/ESEC.zip")

VERSION="$VERSION" NOTES="$NOTES" SIGNATURE="$SIGNATURE" \
ZIP_URL="https://github.com/$REPO/releases/download/$TAG/ESEC.zip" \
python3 -c 'import json, os; print(json.dumps({"version": os.environ["VERSION"], "notes": os.environ["NOTES"], "zip": os.environ["ZIP_URL"], "signature": os.environ["SIGNATURE"]}, indent=2))' \
  > "$DIST/update.json"

# 3. The installer: a disk image with the app and a shortcut to Applications to drag it onto.
STAGE=build/dmg-stage
rm -rf "$STAGE" && mkdir -p "$STAGE"
cp -R build/ESEC.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "ESEC $VERSION" -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$DMG" > /dev/null
rm -rf "$STAGE"

echo "\nBuilt:"; ls -lh "$DIST"

if (( DRY_RUN )); then
  echo "\nDry run: nothing published."
  exit 0
fi

# 4. Publish.
git push origin HEAD
gh release create "$TAG" "$DMG" "$DIST/ESEC.zip" "$DIST/update.json" \
  --repo "$REPO" --target "$(git rev-parse HEAD)" --title "ESEC $VERSION" \
  --notes "$NOTES

---
**Install:** download \`ESEC-$VERSION.dmg\`, open it and drag ESEC into Applications. The first time you open it, macOS asks you to confirm (see [Installing](https://github.com/$REPO#installing)).
**Already have ESEC?** It offers this update by itself, or use ESEC › Check for Updates…"

echo "\nPublished $TAG: https://github.com/$REPO/releases/tag/$TAG"
