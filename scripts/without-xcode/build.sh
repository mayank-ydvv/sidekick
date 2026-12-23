#!/bin/zsh
# Builds or tests Sidekick with only Apple's Command Line Tools (xcode-select --install), no Xcode.
# build.sh and scripts/make-dmg.sh use it by themselves when Xcode isn't there; NO_XCODE=1 forces it.
#   scripts/without-xcode/build.sh app Release    → ~/Library/Caches/Sidekick-build/Release/Sidekick.app (unsigned)
#   scripts/without-xcode/build.sh test           → runs the unit tests
#   STRICT=1 …                                    → fail, not warn, when the Siri actions' description is out of date
set -e
HERE="${0:a:h}"; ROOT="${HERE:h:h}"
WORK="$HOME/Library/Caches/Sidekick-build"   # outside ~/Desktop, whose extended attributes break codesign
cd "$ROOT"
./scripts/fetch-vendor.sh

# WhisperKit comes from Xcode's package manager otherwise. The full commit id is checked by git itself.
WHISPERKIT_VERSION=1.1.0
WHISPERKIT_COMMIT=1e2a163736dfa5a198e637ae44c114e1c6d5cc2d
if [[ "$(cat Vendor/WhisperKit/.commit 2>/dev/null)" != "$WHISPERKIT_COMMIT" ]]; then
  T=$(mktemp -d)
  git -C "$T" init -q
  git -C "$T" fetch -q --depth 1 https://github.com/argmaxinc/WhisperKit.git "$WHISPERKIT_COMMIT"
  git -C "$T" -c advice.detachedHead=false checkout -q FETCH_HEAD
  rm -rf Vendor/WhisperKit && mkdir -p Vendor/WhisperKit/Sources
  cp -R "$T/Sources/ArgmaxCore" "$T/Sources/WhisperKit" Vendor/WhisperKit/Sources/
  cp "$T/LICENSE" Vendor/WhisperKit/
  echo "$WHISPERKIT_COMMIT" > Vendor/WhisperKit/.commit
  rm -rf "$T"
  echo "WhisperKit $WHISPERKIT_VERSION → Vendor/WhisperKit"
fi

# A package folder with links to the sources (Swift packages can't reach outside their own folder).
mkdir -p "$WORK"/{launcher,xctest,runner}
ln -sfn "$ROOT/Sidekick" "$WORK/app"
ln -sfn "$ROOT/SidekickTests" "$WORK/tests"
ln -sfn "$ROOT/Vendor" "$WORK/vendor"
ln -sfn "$ROOT/NotchApps" "$WORK/notchapps"
put() { cmp -s "$1" "$2" || cp "$1" "$2"; }   # untouched files don't cause a rebuild
put "$HERE/Package.swift" "$WORK/Package.swift"
put "$HERE/launcher.c" "$WORK/launcher/main.c"
put "$HERE/XCTest.swift" "$WORK/xctest/XCTest.swift"
put "$HERE/RunTests.swift" "$WORK/runner/main.swift"

compile() {   # compile <debug|release> <product>
  local log="$WORK/build-$1.log" out="$WORK/.build-$1"   # a folder each, so tests and a release can build at once
  # SwiftPM doesn't notice changed settings or new files in NotchApps (a folder's date changes when files come or go).
  [[ -n "$(find "$ROOT/NotchApps" \( -name Package.swift -o -type d \) -newer "$out/$1.yaml" 2>/dev/null)" ]] && touch "$WORK/Package.swift"
  if swift build --package-path "$WORK" --scratch-path "$out" -c "$1" --product "$2" > "$log" 2>&1; then
    # Callback helpers from Swift 6 mode and Swift 5 mode share a name but not a layout, so a module that has some and
    # is in the other mode crashes the app at run time (see NotchApps/Package.swift).
    local m bad=""
    for m in $(grep -E '"-swift-version","6"' "$out/$1.yaml" | sed -nE 's/.*"-module-name","([^"]+)".*/\1/p' | sort -u); do
      nm "$out/$1/$m.build"/**/*.o(N) 2>/dev/null | grep -qE ' T _\$s.*T[zZ]_$' && bad+=" $m"
    done
    [[ -z "$bad" ]] && return 0
    echo "** BUILD FAILED ** has to be compiled in Swift 5 mode like the app:$bad"
    return 1
  fi
  grep -E "\.swift:[0-9]+:[0-9]+: error|^error: |^ld: |Undefined symbols" "$log" | sort -u | cut -c1-300 | head -20
  echo "** BUILD FAILED ** (full log: $log)"
  return 1
}

assemble() {   # assemble <program> <path/to/Sidekick.app>
  local C="$2/Contents" R="$2/Contents/Resources" T
  rm -rf "$2"; mkdir -p "$C/MacOS" "$C/Frameworks" "$R"
  cp "$1" "$C/MacOS/Sidekick"
  strip -S "$C/MacOS/Sidekick" 2>/dev/null   # debug info names folders on this Mac
  printf 'APPL????' > "$C/PkgInfo"

  # Info.plist: fill in what Xcode would. The version comes from project.yml, like there.
  local V N
  V=$(sed -nE 's/.*CFBundleShortVersionString: *"(.*)".*/\1/p' project.yml)
  N=$(sed -nE 's/.*CFBundleVersion: *"(.*)".*/\1/p' project.yml)
  [[ -n "$V" && -n "$N" ]] || { echo "no version in project.yml"; return 1; }
  sed -e 's/\$(DEVELOPMENT_LANGUAGE)/en/' -e 's/\$(EXECUTABLE_NAME)/Sidekick/' -e 's/\$(PRODUCT_NAME)/Sidekick/' \
      -e 's/\$(PRODUCT_BUNDLE_IDENTIFIER)/com.mayankyadav.sidekick/' Sidekick/Info.plist > "$C/Info.plist"
  grep -q '\$(' "$C/Info.plist" && { echo "Info.plist has a setting this script doesn't fill in"; return 1; }
  plutil -replace CFBundleShortVersionString -string "$V" "$C/Info.plist"
  plutil -replace CFBundleVersion -string "$N" "$C/Info.plist"
  plutil -replace CFBundleIconFile -string AppIcon "$C/Info.plist"
  plutil -replace CFBundleSupportedPlatforms -json '["MacOSX"]' "$C/Info.plist"

  # Resources: prompts and skills sit loose in the bundle, and the icon is made from the asset catalog's pictures.
  find Sidekick/Resources -type f -not -path "*.xcassets/*" -not -name ".DS_Store" -exec cp {} "$R/" \;
  T=$(mktemp -d)
  mkdir "$T/AppIcon.iconset"
  cp Sidekick/Resources/Assets.xcassets/AppIcon.appiconset/*.png "$T/AppIcon.iconset/"
  iconutil -c icns "$T/AppIcon.iconset" -o "$R/AppIcon.icns"
  rm -rf "$T"
  local P="$R/GRDB_GRDB.bundle/Contents"
  mkdir -p "$P/Resources"
  cp Vendor/GRDB/GRDB/PrivacyInfo.xcprivacy "$P/Resources/"
  plutil -create xml1 "$P/Info.plist"
  plutil -insert CFBundleIdentifier -string grdb.GRDB.resources "$P/Info.plist"
  plutil -insert CFBundleName -string GRDB_GRDB "$P/Info.plist"
  plutil -insert CFBundlePackageType -string BNDL "$P/Info.plist"

  # Siri and Shortcuts read this description of SidekickIntents.swift. Only Xcode can write it, so a copy is kept here.
  if [[ "$(shasum -a 256 Sidekick/App/SidekickIntents.swift | cut -d' ' -f1)" != "$(cat "$HERE/intents.sha256")" ]]; then
    echo "SidekickIntents.swift changed: Siri and Shortcuts won't see that until Metadata.appintents is refreshed with Xcode"
    echo "(build there, then copy the app's Contents/Resources/Metadata.appintents and the file's sha256 to scripts/without-xcode)"
    [[ -z "${STRICT:-}" ]] || return 1
  fi
  cp -R "$HERE/Metadata.appintents" "$R/"

  # The licence of the code apps in the notch is based on travels with the app.
  cp NotchApps/LICENSE "$R/NotchApps-LICENSE.txt"

  # Now-playing helper (see project.yml).
  clang -dynamiclib -fobjc-arc -O2 -arch arm64 -mmacosx-version-min=14.2 -framework Foundation -framework AppKit \
    Helpers/NowPlaying/NowPlayingAdapter.m -o "$R/NowPlayingAdapter.dylib"
  cp Helpers/NowPlaying/nowplaying.pl "$R/"

  cp Vendor/sherpa/lib/{libsherpa-onnx-c-api,libonnxruntime}.dylib "$C/Frameworks/"
  local S="$C/Frameworks/Sparkle.framework"
  ditto --noextattr Vendor/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$S"
  rm -rf "$S"/{Headers,PrivateHeaders,Modules} "$S"/Versions/B/{Headers,PrivateHeaders,Modules}
  xattr -cr "$2"
}

case "$1" in
  test)
    compile debug RunTests
    HOST="$WORK/TestHost/Sidekick.app"
    assemble "$WORK/.build-debug/debug/RunTests" "$HOST" > /dev/null
    ./scripts/sign-app.sh "$HOST" - 2>/dev/null
    export ASYNC_NOT_THROWING="$(grep -rhoE 'func test[A-Za-z0-9_]*\(\) async \{' SidekickTests | sed -E 's/func (test[A-Za-z0-9_]*).*/\1/' | tr '\n' ' ')"
    "$HOST/Contents/MacOS/Sidekick" > "$WORK/tests.log" 2>&1 && ok=1 || ok=0
    grep -E "^(FAIL|slow|ran|no tests)|Fatal error" "$WORK/tests.log" || true
    [[ $ok == 1 ]] && echo "** TEST SUCCEEDED **" || { echo "** TEST FAILED ** (full log: $WORK/tests.log)"; exit 1; }
    ;;
  app)
    CONFIG="${2:-Release}"
    compile "${CONFIG:l}" SidekickApp
    assemble "$WORK/.build-${CONFIG:l}/${CONFIG:l}/SidekickApp" "$WORK/$CONFIG/Sidekick.app"
    echo "** BUILD SUCCEEDED **"
    ;;
  *) echo "usage: $0 app [Release|Debug] | test"; exit 1 ;;
esac
