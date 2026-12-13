#!/bin/zsh
# Build Deckhand.app with SwiftPM (works with Command Line Tools only; no Xcode needed).
#   scripts/build-app.sh            -> universal (arm64 + x86_64) Release, build/Deckhand.app
#   scripts/build-app.sh --native   -> host-arch only, faster for iteration
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
MODE=${1:-universal}
APP=build/Deckhand.app
CONFIG=release

archs=(arm64 x86_64)
[[ $MODE == --native ]] && archs=($(uname -m))

bins=()
for a in $archs; do
  echo "==> swift build ($a)"
  swift build -c $CONFIG --product Deckhand --triple ${a}-apple-macosx15.0 >&2
  # Ask SwiftPM where it put the binary: SwiftPM 6.4+ uses .build/out/Products/<Config>,
  # the same folder for every arch, so copy each one out before the next build overwrites it.
  bin="$(swift build -c $CONFIG --product Deckhand --triple ${a}-apple-macosx15.0 --show-bin-path)/Deckhand"
  mkdir -p build/arch && cp "$bin" build/arch/Deckhand-$a
  bins+=("build/arch/Deckhand-$a")
done

rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
if (( ${#bins} > 1 )); then
  lipo -create $bins -output $APP/Contents/MacOS/Deckhand
else
  cp $bins[1] $APP/Contents/MacOS/Deckhand
fi
cp Support/Info.plist $APP/Contents/Info.plist
cp -R Resources/client $APP/Contents/Resources/client
cp -R Resources/bin $APP/Contents/Resources/bin
cp Resources/default-config.json $APP/Contents/Resources/
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns $APP/Contents/Resources/
chmod +x $APP/Contents/Resources/bin/*

# Ad-hoc by default. Set DECKHAND_SIGN_IDENTITY to a local signing identity (for example a
# self-signed "Development" certificate) so macOS keeps Accessibility, Automation and Screen
# Recording grants across rebuilds; ad-hoc signatures change every build, and the grants go.
codesign --force --deep --sign "${DECKHAND_SIGN_IDENTITY:--}" $APP
echo "==> $(lipo -archs $APP/Contents/MacOS/Deckhand) : $ROOT/$APP"
