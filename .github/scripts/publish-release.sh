#!/usr/bin/env bash
#
# Creates the GitHub release for a live555 version tag (tag == release date),
# using the upstream changelog section as release notes. Idempotent: exits
# quietly if the release already exists or if HEAD carries no release tag.
#
# Environment variables:
#   VERSION    version to publish (default: tag on HEAD, or GITHUB_REF_NAME)
#   BASE_URL   download site     (default: https://download.live555.com)
#   DRY_RUN    "1" = print notes, create nothing (default: 0)
#
set -Eeuo pipefail

BASE_URL="${BASE_URL:-https://download.live555.com}"
DRY_RUN="${DRY_RUN:-0}"
VERSION="${VERSION:-}"

log() { printf '[publish-release] %s\n' "$*"; }

if [[ -z $VERSION ]]; then
  if [[ ${GITHUB_REF_TYPE:-} == tag ]]; then
    VERSION="$GITHUB_REF_NAME"
  else
    # Tag on HEAD if any; otherwise the newest release tag merged into HEAD, so
    # that a missing release can still be recovered on an already-synced branch.
    VERSION="$(git describe --tags --exact-match 2>/dev/null || true)"
    if [[ -z $VERSION ]]; then
      VERSION="$(git tag --merged HEAD --list --sort=-v:refname '20*' 2>/dev/null | head -n 1)"
    fi
  fi
fi

if [[ ! $VERSION =~ ^[0-9][0-9][0-9][0-9]\.[0-9][0-9]\.[0-9][0-9]$ ]]; then
  log "no release tag on HEAD - nothing to publish"
  exit 0
fi
log "Version: $VERSION"

if [[ $DRY_RUN != 1 ]] && gh release view "$VERSION" >/dev/null 2>&1; then
  log "release $VERSION already exists - nothing to do"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Release notes: the changelog section of this version, verbatim.
curl -fsSL --retry 3 --retry-delay 10 "$BASE_URL/changelog.txt" -o "$TMP/changelog.txt" ||
  { log "ERROR: cannot download changelog.txt"; exit 1; }

awk -v start="$VERSION:" '
  $0 == start { on = 1; next }
  on && /^[0-9][0-9][0-9][0-9]\.[0-9][0-9]\.[0-9][0-9]:$/ { exit }
  on { print }
' "$TMP/changelog.txt" > "$TMP/section.txt"
[[ -s $TMP/section.txt ]] || { log "ERROR: no changelog section for $VERSION"; exit 1; }

{
  printf 'Official release: %s/live.%s.tar.gz\n\n' "$BASE_URL" "$VERSION"
  printf '## Changes\n\n'
  cat "$TMP/section.txt"
} > "$TMP/notes.md"

if [[ $DRY_RUN == 1 ]]; then
  cat "$TMP/notes.md"
  log "DRY_RUN=1 - no release created"
  exit 0
fi

gh release create "$VERSION" \
  --title "live555 $VERSION" \
  --notes-file "$TMP/notes.md" \
  --verify-tag
log "Published release $VERSION"
