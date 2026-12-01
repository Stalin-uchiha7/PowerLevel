#!/bin/sh
# Cuts a release in one go: bumps version.txt, tags, waits for the Release workflow, then updates the Homebrew tap.
# Safe to re-run after a failed attempt. Usage: scripts/release.sh VERSION [TAP_DIR]
set -eu
VERSION=$1
TAG="v$VERSION"
PATH="/opt/homebrew/bin:$PATH"
cd "$(dirname "$0")/.."
TAP=$(cd "${2:-../homebrew-powerlevel}" && pwd)
authgit() { git -c credential.helper= -c credential.helper='!gh auth git-credential' "$@"; }
checksum() { gh release download "$TAG" -p '*.sha256' -O - 2>/dev/null | cut -d' ' -f1; }

[ -z "$(git status --porcelain)" ] || { echo "Uncommitted changes here; commit or stash them first." >&2; exit 1; }
[ -d "$TAP/Casks" ] || { echo "No tap clone at $TAP" >&2; exit 1; }

if [ "$(checksum | wc -c)" -ne 65 ]; then
  if [ "$(cat version.txt)" != "$VERSION" ]; then
    echo "$VERSION" > version.txt
    git commit -qam "Release $VERSION"
  fi
  authgit push -q origin HEAD
  # A tag left on another commit by a failed attempt is replaced.
  if [ "$(git rev-parse -q --verify "refs/tags/$TAG^{commit}" || true)" != "$(git rev-parse HEAD)" ]; then
    git tag -d "$TAG" >/dev/null 2>&1 || true
    authgit push -q origin ":refs/tags/$TAG" 2>/dev/null || true
    git tag "$TAG"
  fi
  authgit push -q origin "$TAG"
  echo "Tagged $TAG. Waiting for GitHub to build the release (a few minutes, longer if its queue is busy)..."
  tries=0
  until [ "$(checksum | wc -c)" -eq 65 ]; do
    tries=$((tries + 1))
    [ "$tries" -le 180 ] || { echo "No release after 30 minutes. Check the repo's Actions tab, then re-run this." >&2; exit 1; }
    sleep 10
  done
fi

SHA=$(checksum)
./scripts/make-cask.sh "$VERSION" "$SHA" > "$TAP/Casks/powerlevel.rb"
cd "$TAP"
git add Casks/powerlevel.rb
git diff --cached --quiet || git commit -qm "powerlevel $VERSION"
authgit push -q origin HEAD
echo "Released $VERSION and updated the Homebrew cask."
