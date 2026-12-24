#!/bin/zsh
# Publishes a Sidekick release on GitHub: the DMG, a Sparkle appcast signed with the update key, and the notes from
# this version's section of CHANGELOG.md. Installed copies find it within a day (settings → general → updates).
#   ./scripts/release.sh             → a draft (only you see it on GitHub); check it, then press "publish" there
#   ./scripts/release.sh --publish   → public right away
# The DMG is notarized when DEVELOPER_ID and NOTARY_PROFILE are set (see scripts/make-dmg.sh); otherwise people
# open it once via System Settings → Privacy & Security → "Open Anyway".
# The update key lives outside the repo (back it up: without it, installed copies can't take new updates):
#   ~/Library/Application Support/Sidekick Release/sparkle_private_key   (or set SPARKLE_KEY_FILE)
set -e
cd "$(dirname "$0")/.."
REPO=mayank-ydvv/sidekick
KEY="${SPARKLE_KEY_FILE:-$HOME/Library/Application Support/Sidekick Release/sparkle_private_key}"
DRAFT=--draft; [[ "$1" == "--publish" ]] && DRAFT=""
VERSION=$(grep 'CFBundleShortVersionString:' project.yml | sed -E 's/.*"(.*)".*/\1/')
TAG="v$VERSION"

[[ -f "$KEY" ]] || { echo "missing the update signing key: $KEY"; exit 1; }
[[ -z "$(git status --porcelain -- Sidekick project.yml CHANGELOG.md)" ]] || { echo "commit your changes first"; exit 1; }
git fetch -q origin main
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "push main first (this release is built from it)"; exit 1; }
gh release view "$TAG" -R "$REPO" >/dev/null 2>&1 && { echo "$TAG already exists on GitHub — bump the version in project.yml"; exit 1; }

WORK=$(mktemp -d)
awk -v v="## $VERSION" 'index($0, v) == 1 { f = 1; next } /^## / { if (f) exit } f' CHANGELOG.md > "$WORK/changes.md"
[[ -s "$WORK/changes.md" ]] || { echo "add a '## $VERSION' section to CHANGELOG.md"; exit 1; }

./scripts/make-dmg.sh
DMG="build/dist/Sidekick-$VERSION.dmg"

# Appcast: one item for this DMG, signed with the update key, with the changes embedded as release notes.
FEED="$WORK/feed"; mkdir -p "$FEED"
cp "$DMG" "$FEED/"
python3 - "$WORK/changes.md" "$FEED/Sidekick-$VERSION.html" <<'PY'
import html, re, sys
out = []
for line in open(sys.argv[1]):
    line = line.strip()  # indented points too
    if not line.startswith("- "): continue
    t = html.escape(line[2:])
    t = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", t)
    t = re.sub(r"`(.+?)`", r"<code>\1</code>", t)
    out.append(f"<li>{t}</li>")
open(sys.argv[2], "w").write("<ul>\n" + "\n".join(out) + "\n</ul>\n")
PY
Vendor/Sparkle/bin/generate_appcast --ed-key-file "$KEY" --embed-release-notes \
  --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" \
  --link "https://github.com/$REPO" -o "$FEED/appcast.xml" "$FEED"
grep -q 'sparkle:edSignature' "$FEED/appcast.xml" || { echo "appcast isn't signed"; exit 1; }

NOTARIZED=0; [[ -n "${DEVELOPER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]] && NOTARIZED=1
{
  cat "$WORK/changes.md"
  echo
  echo "### Install"
  echo "1. Download **Sidekick-$VERSION.dmg** below, open it and drag Sidekick into Applications."
  if [[ $NOTARIZED == 0 ]]; then
    echo "2. The first time, macOS says it can't check Sidekick for malware (it isn't notarized yet). Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Sidekick, then confirm."
    echo "3. After that it opens normally, and updates install by themselves."
  else
    echo "2. Open it. Updates install by themselves."
  fi
  echo
  echo "Needs macOS 14.2 or later on an Apple silicon Mac."
} > "$WORK/notes.md"

# Also as plain "Sidekick.dmg", so .../releases/latest/download/Sidekick.dmg (the README's link) is always the newest.
cp "$DMG" "$WORK/Sidekick.dmg"
gh release create "$TAG" -R "$REPO" --target main --title "Sidekick $VERSION" --notes-file "$WORK/notes.md" $DRAFT \
  "$DMG" "$WORK/Sidekick.dmg" "$FEED/appcast.xml"
[[ -n "$DRAFT" ]] && echo "draft $TAG created — review it on GitHub and press publish when ready" || echo "published $TAG"
