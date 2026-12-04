#!/bin/zsh
# Publishes a release: uploads the notarized DMGs to the download server behind
# alwayson.emplv.com (the versioned files, plus the stable names the landing page links to:
# AlwaysOn.dmg, AlwaysOn-Lite.dmg), then creates the GitHub release v<version> with the
# CHANGELOG.md notes and both DMGs attached.
#
#   ./release.sh && ./release.sh --lite
#   PUBLISH_HOST=user@host ./publish.sh
#
# PUBLISH_HOST: the server's SSH login. It isn't stored here because this repo is public.
# The server's Caddy (emplv.com repo, deploy/emplv-com.caddy) serves /srv/alwayson/downloads
# at https://alwayson.emplv.com/downloads/.
#
# The GitHub release needs gh logged in, a "## <version>" section in CHANGELOG.md, and, unless
# the tag v<version> already exists, the release commit pushed to origin/main (the tag goes on
# HEAD). A release that already exists on GitHub is left as is.
set -euo pipefail
cd "${0:A:h}"

: "${PUBLISH_HOST:?set PUBLISH_HOST=user@host}"
REMOTE_DIR=/srv/alwayson/downloads
SITE=https://alwayson.emplv.com
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
TAG="v$VERSION"
FILES=("build/AlwaysOn-$VERSION.dmg" "build/AlwaysOn-Lite-$VERSION.dmg")

fail() { echo "error: $*" >&2; exit 1; }

# This version's section of CHANGELOG.md, without its "## <version> (<date>)" heading.
changelog_notes() {
  awk -v heading="## $VERSION " 'index($0, heading) == 1 { on = 1; next } /^## / { on = 0 } on' \
    CHANGELOG.md
}

# Checked before anything is uploaded, so a release never goes out half done.
check_github_ready() {
  command -v gh >/dev/null || fail "gh (GitHub CLI) missing; it creates the GitHub release"
  gh auth status >/dev/null 2>&1 || fail "gh isn't logged in; run: gh auth login"
  [[ -n "${NOTES//[[:space:]]/}" ]] \
    || fail "CHANGELOG.md has no \"## $VERSION\" section; add the release notes first"
  git fetch -q --tags origin
  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && return
  git diff --quiet HEAD -- Info.plist CHANGELOG.md \
    || fail "Info.plist or CHANGELOG.md has uncommitted changes; commit the release first"
  git merge-base --is-ancestor HEAD origin/main \
    || fail "HEAD isn't on origin/main; push the release commit first (the tag $TAG goes on it)"
}

create_github_release() {
  if gh release view "$TAG" >/dev/null 2>&1; then
    echo "$TAG is already on GitHub; leaving it as is"
    return
  fi
  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git tag "$TAG" HEAD
  git push -q origin "refs/tags/$TAG"
  local body="$NOTES

**Download:** [Always On]($SITE/downloads/AlwaysOn-$VERSION.dmg) (Full) · [Always On Lite]($SITE/downloads/AlwaysOn-Lite-$VERSION.dmg) (no lid-closed mode, never asks for admin rights). macOS 13+, Apple silicon and Intel, signed and notarized."
  gh release create "$TAG" --verify-tag --latest --title "Always On $VERSION" --notes "$body" \
    "${FILES[@]}"
}

NOTES=$(changelog_notes)
check_github_ready

for file in "${FILES[@]}"; do
  if [[ ! -f "$file" ]]; then
    echo "error: $file missing; run ./release.sh and ./release.sh --lite first" >&2
    exit 1
  fi
  if ! xcrun stapler validate "$file" >/dev/null 2>&1; then
    echo "error: $file isn't notarized and stapled; Gatekeeper would block it" >&2
    exit 1
  fi
done

echo "==> Uploading $VERSION to $PUBLISH_HOST:$REMOTE_DIR"
ssh "$PUBLISH_HOST" "sudo install -d -m 755 -o \$(id -un) $REMOTE_DIR"
scp "${FILES[@]}" "$PUBLISH_HOST:$REMOTE_DIR/"

# Swap the stable names in with a rename, so a download never gets a half-copied file.
ssh "$PUBLISH_HOST" "set -e; cd $REMOTE_DIR
  for name in AlwaysOn AlwaysOn-Lite; do
    cp -f \$name-$VERSION.dmg .\$name.dmg.tmp && mv -f .\$name.dmg.tmp \$name.dmg
  done
  chmod 644 *.dmg && ls -la"

echo "==> Checking the public URLs"
for name in AlwaysOn AlwaysOn-Lite; do
  curl -fsSI "$SITE/downloads/$name.dmg" | head -1
done

echo "==> GitHub release $TAG"
create_github_release
