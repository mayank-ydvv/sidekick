#!/bin/zsh
# Retakes the README screenshots (docs/screenshots) and demo GIF (docs/demo.gif) with made-up sample data.
# Runs the installed app in a throwaway home folder, so your real chats, notes, keys and settings are never used.
set -euo pipefail
cd "${0:a:h}/.."
APP=/Applications/Sidekick.app
HOME_DIR=$(mktemp -d) OUT=$(mktemp -d) GIF_HOME=$(mktemp -d) GIF_OUT=$(mktemp -d)
trap 'rm -rf "$HOME_DIR" "$OUT" "$GIF_HOME" "$GIF_OUT"' EXIT
running=$(pgrep -xq Sidekick && echo yes || echo no)
osascript -e 'quit app "Sidekick"' 2>/dev/null || true; sleep 2
CFFIXED_USER_HOME="$HOME_DIR" perl -e 'alarm 90; exec @ARGV' "$APP/Contents/MacOS/Sidekick" -readmeShots "$OUT" 2>/dev/null | grep '^README'
# Trim the empty space under the command card (its panel is taller than the card).
swift - "$OUT/ai-command.png" 456 <<'SWIFT'
import AppKit
let a = CommandLine.arguments, url = URL(fileURLWithPath: a[1])
let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
let out = img.cropping(to: CGRect(x: 0, y: 0, width: img.width, height: min(img.height, Int(a[2])!)))!
let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dst, out, nil); CGImageDestinationFinalize(dst)
SWIFT
mkdir -p docs/screenshots && cp "$OUT"/*.png docs/screenshots/
# The GIF gets its own fresh home (its sample chat has no answer yet: it streams in).
CFFIXED_USER_HOME="$GIF_HOME" perl -e 'alarm 150; exec @ARGV' "$APP/Contents/MacOS/Sidekick" -readmeGif "$GIF_OUT" 2>/dev/null | grep '^README'
cp "$GIF_OUT/demo.gif" docs/demo.gif
[[ $running == yes ]] && open -a "$APP"
echo "updated docs/screenshots and docs/demo.gif"
