#!/bin/zsh
# Signs Sidekick.app from the inside out: Sparkle's helpers, then embedded dylibs/frameworks/bundles, then the app.
#   scripts/sign-app.sh <path/to/Sidekick.app> <identity>     ("Sidekick Dev", a Developer ID, or "-" for ad-hoc)
set -e
cd "$(dirname "$0")/.."
APP="$1"; ID="$2"
TS="--timestamp"; [[ "$ID" == "-" || "$ID" == "Sidekick Dev" ]] && TS="--timestamp=none"
sign() { codesign --force --options runtime $TS --sign "$ID" "$@"; }

# Sparkle's own order (sparkle-project.org/documentation/sandboxing): XPC services, Autoupdate, Updater.app, framework.
V="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
if [[ -d "$V" ]]; then
  [[ -d "$V/XPCServices/Installer.xpc" ]] && sign "$V/XPCServices/Installer.xpc"
  [[ -d "$V/XPCServices/Downloader.xpc" ]] && sign --preserve-metadata=entitlements "$V/XPCServices/Downloader.xpc"
  sign "$V/Autoupdate"
  sign "$V/Updater.app"
fi
# Deepest first (-d), so a framework is sealed after anything inside it.
find -d "$APP/Contents" \( -name "*.dylib" -o -name "*.framework" -o -name "*.bundle" \) -print0 | xargs -0 -I{} codesign --force --options runtime $TS --sign "$ID" {}
codesign --force --options runtime $TS --entitlements Sidekick/Sidekick.entitlements --sign "$ID" "$APP"
codesign --verify --deep --strict "$APP"
