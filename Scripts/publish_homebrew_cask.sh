#!/bin/bash
# Point the Homebrew cask at a published release. release.sh runs this last on every release;
# run it by hand to retry or to catch the cask up.
#
# Usage:  Scripts/publish_homebrew_cask.sh TAG
#         Scripts/publish_homebrew_cask.sh --check-access   (can this machine update the tap?)
#
# The checksum comes from the release asset itself, so the cask always matches the file users
# download. Safe to re-run: an up-to-date cask is left alone.

set -euo pipefail

REPO="Smash-Dash/WonderWhisper-macOS"
TAP="dkapo88/homebrew-tap"
CASK="Casks/wonderwhisper.rb"

fail() { echo "ERROR: $*" >&2; exit 1; }

if [ "${1:-}" = "--check-access" ]; then
  [ "$(gh api "repos/$TAP" --jq .permissions.push)" = "true" ] \
    || fail "gh cannot push to $TAP. Run 'gh auth switch' or 'gh auth login' first."
  exit 0
fi

TAG="${1:-}"
[[ "$TAG" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}(\.[0-9]{1,2})?$ ]] \
  || fail "usage: Scripts/publish_homebrew_cask.sh YYYY-MM-DD[.N]"

DIGEST="$(gh api "repos/$REPO/releases/tags/$TAG" \
  --jq ".assets[] | select(.name == \"WonderWhisper-$TAG.dmg\") | .digest")"
[[ "$DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]] \
  || fail "release $TAG has no WonderWhisper-$TAG.dmg with a SHA-256 digest (got '$DIGEST')."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Read the blob SHA before the content: if the cask changes in between, GitHub rejects the update.
BLOB="$(gh api "repos/$TAP/contents/$CASK" --jq .sha)"
gh api "repos/$TAP/contents/$CASK" -H "Accept: application/vnd.github.raw" > "$WORK/old.rb"

for field in version sha256; do
  [ "$(grep -cE "^  $field \"[^\"]*\"$" "$WORK/old.rb")" = 1 ] \
    || fail "$TAP/$CASK does not have exactly one '$field' line; update it by hand."
done
sed -E -e "s/^  version \"[^\"]*\"$/  version \"$TAG\"/" \
  -e "s/^  sha256 \"[^\"]*\"$/  sha256 \"${DIGEST#sha256:}\"/" "$WORK/old.rb" > "$WORK/new.rb"

if cmp -s "$WORK/old.rb" "$WORK/new.rb"; then
  echo "Homebrew cask already at $TAG; nothing to publish."
  exit 0
fi

gh api -X PUT "repos/$TAP/contents/$CASK" --silent \
  -f message="wonderwhisper $TAG" -f sha="$BLOB" \
  -f content="$(base64 < "$WORK/new.rb" | tr -d '\n')"
echo "Homebrew cask published for $TAG"
