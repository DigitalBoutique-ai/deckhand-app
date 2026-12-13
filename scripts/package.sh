#!/bin/zsh
# Universal Release build, ad-hoc signed, zipped into dist/. Does NOT notarize or publish.
set -euo pipefail
cd "${0:A:h}/.."
scripts/es5-check.sh
swift run -c release DeckhandChecks
scripts/build-app.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Support/Info.plist)
mkdir -p dist
ZIP=dist/Deckhand-$VERSION-universal.zip
rm -f $ZIP
codesign --verify --deep --strict build/Deckhand.app
/usr/libexec/PlistBuddy -c "Print LSUIElement" build/Deckhand.app/Contents/Info.plist | grep -q true || { echo "Info.plist lost LSUIElement" >&2; exit 1; }
ditto -c -k --sequesterRsrc --keepParent build/Deckhand.app $ZIP
shasum -a 256 $ZIP | tee $ZIP.sha256
echo "==> $ZIP (ad-hoc signed, not notarized)"
