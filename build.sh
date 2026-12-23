#!/bin/zsh
# Builds outside the Desktop folder: iCloud/Finder xattrs there break codesign.
#   ./build.sh            build (Debug)
#   ./build.sh test       run unit tests
#   ./build.sh install    build and copy to /Applications/Sidekick.app
# Without Xcode (or with NO_XCODE=1) it builds with the Command Line Tools: scripts/without-xcode/build.sh.
set -e
cd "$(dirname "$0")"
# Vendored packages have no .git; without a ceiling, git climbs into parent folders (slow or stuck in iCloud).
export GIT_CEILING_DIRECTORIES="$(dirname "$PWD")"
DD="$HOME/Library/Developer/Xcode/DerivedData/Sidekick-cli"
# install defaults to an optimized Release build; build/test default to Debug.
if [[ "$1" == "uitest" ]]; then
  # Drives the installed app with synthesized keyboard/mouse input (dry run: no API calls, no typing into other apps).
  pkill -x Sidekick || true; sleep 1
  /Applications/Sidekick.app/Contents/MacOS/Sidekick -uiTest YES 2>/dev/null | grep -E "^UI "
  exit ${pipestatus[1]}
fi
if [[ "$1" == "install" ]]; then CONFIG="${CONFIG:-Release}"; else CONFIG="${CONFIG:-Debug}"; fi
APP="$DD/Build/Products/$CONFIG/Sidekick.app"
XCODE=1
if [[ -n "${NO_XCODE:-}" ]] || ! xcodebuild -version >/dev/null 2>&1; then
  XCODE=0
  APP="$HOME/Library/Caches/Sidekick-build/$CONFIG/Sidekick.app"
  [[ "$1" == "test" ]] && exec ./scripts/without-xcode/build.sh test
else
  ./scripts/fetch-vendor.sh
  xcodegen generate --quiet
fi
if [[ "$1" == "uitest" ]]; then
  # Drives the installed app with synthesized keyboard/mouse input (dry run: no API calls, no typing into other apps).
  pkill -x Sidekick || true; sleep 1
  /Applications/Sidekick.app/Contents/MacOS/Sidekick -uiTest YES 2>/dev/null | grep -E "^UI "
  exit ${pipestatus[1]}
fi
if [[ "$1" == "install" ]]; then
  if [[ $XCODE == 0 ]]; then
    ./scripts/without-xcode/build.sh app "$CONFIG" || { echo "(not installed)"; exit 1; }
  else
    xcodebuild -project Sidekick.xcodeproj -scheme Sidekick -configuration "$CONFIG" -derivedDataPath "$DD" build > /tmp/sidekick-build.log 2>&1 \
      || { grep -E "error" /tmp/sidekick-build.log | head -20; echo "** BUILD FAILED ** (not installed; full log: /tmp/sidekick-build.log)"; exit 1; }
    echo "** BUILD SUCCEEDED **"
  fi
  # Quitting puts back any window it has under the notch, so give it a moment.
  pkill -x Sidekick || true
  for _ in {1..50}; do pgrep -x Sidekick >/dev/null || break; sleep 0.1; done
  # Keep the one that works until the new one has shown it stays open.
  PREV="$HOME/Library/Caches/Sidekick-build/previous/Sidekick.app"
  rm -rf "$PREV"; mkdir -p "${PREV:h}"
  [[ -d /Applications/Sidekick.app ]] && mv /Applications/Sidekick.app "$PREV"
  ditto "$APP" /Applications/Sidekick.app
  # Re-sign with a stable identity so permission grants survive rebuilds (see scripts/setup-signing.sh).
  if security find-identity -p codesigning | grep -q '"Sidekick Dev"'; then
    ./scripts/sign-app.sh /Applications/Sidekick.app "Sidekick Dev"
    echo "signed with 'Sidekick Dev' (stable permissions)"
  else
    ./scripts/sign-app.sh /Applications/Sidekick.app -
    echo "note: ad-hoc signed — run scripts/setup-signing.sh once so permissions survive rebuilds"
  fi
  echo "installed: /Applications/Sidekick.app"
  # Start it and make sure it stays up: some mistakes only show when the real app starts.
  open -g -a /Applications/Sidekick.app
  for _ in {1..8}; do
    sleep 1
    pgrep -x Sidekick >/dev/null && continue
    echo "** SIDEKICK DIDN'T STAY OPEN ** (see ~/Library/Logs/DiagnosticReports)"
    if [[ -d "$PREV" ]]; then
      rm -rf /Applications/Sidekick.app
      ditto "$PREV" /Applications/Sidekick.app
      open -g -a /Applications/Sidekick.app
      echo "put the previous Sidekick back"
    fi
    exit 1
  done
  echo "running"
else
  if [[ $XCODE == 0 ]]; then
    ./scripts/without-xcode/build.sh app "$CONFIG"
  else
    xcodebuild -project Sidekick.xcodeproj -scheme Sidekick -configuration "$CONFIG" -derivedDataPath "$DD" "${@:-build}"
  fi
  # Plain builds get the same stable identity as the installed app, so running them never asks for
  # permissions (Bluetooth, location, microphone…) again. Test runs keep Xcode's own signing.
  if [[ -z "$1" || "$1" == "build" ]] && security find-identity -p codesigning | grep -q '"Sidekick Dev"'; then
    ./scripts/sign-app.sh "$APP" "Sidekick Dev" 2>/dev/null \
      && echo "signed with 'Sidekick Dev' (same permissions as the installed app)"
  fi
  echo "app: $APP"
fi
