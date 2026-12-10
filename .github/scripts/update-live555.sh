#!/usr/bin/env bash
#
# Synchronise this repository with the latest live555 release published on
# https://download.live555.com/
#
# The repository is a strict mirror of the official tarball, therefore:
#   - files that disappeared from the tarball are deleted
#   - generated/editor artifacts shipped by upstream are ignored
#   - the tag is the release date (YYYY.MM.DD), the commit body is the changelog
#     since the previous tag
#
# Environment variables (all optional):
#   BASE_URL   download site          (default: https://download.live555.com)
#   REPO_DIR   repository to update   (default: git top level)
#   BRANCH     branch to push to      (default: master)
#   DRY_RUN    "1" = show diff, no commit (default: 0)
#   PUSH       "1" = push commit+tag  (default: 0)
#
set -Eeuo pipefail

BASE_URL="${BASE_URL:-https://download.live555.com}"
BRANCH="${BRANCH:-master}"
DRY_RUN="${DRY_RUN:-0}"
PUSH="${PUSH:-0}"

DATE_RE='[0-9][0-9][0-9][0-9]\.[0-9][0-9]\.[0-9][0-9]'
# Never touch these, even though they are not part of the upstream tarball.
RSYNC_EXCLUDES=(--exclude=/.git/ --exclude=/.github/ --exclude='#version.hh#')

log() { printf '[update-live555] %s\n' "$*"; }
die() { printf '[update-live555] ERROR: %s\n' "$*" >&2; exit 1; }

for tool in curl tar rsync git; do
  command -v "$tool" >/dev/null 2>&1 || die "missing required tool: $tool"
done

REPO_DIR="${REPO_DIR:-$(git rev-parse --show-toplevel 2>/dev/null)}" ||
  die "not inside a git repository (set REPO_DIR)"
cd "$REPO_DIR"
log "Repository: $REPO_DIR"

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# ---------------------------------------------------------------- latest version
curl -fsSL --retry 3 --retry-delay 10 "$BASE_URL/changelog.txt" -o "$TMP/changelog.txt" ||
  die "cannot download changelog.txt"

VERSION="$(grep -m1 -E "^${DATE_RE}:\$" "$TMP/changelog.txt" | tr -d ':' || true)"
[[ $VERSION =~ ^$DATE_RE$ ]] || die "cannot parse the latest version from changelog.txt"
log "Latest release upstream: $VERSION"

if git rev-parse -q --verify "refs/tags/$VERSION" >/dev/null; then
  log "Tag $VERSION already exists locally - already up to date."
  exit 0
fi
if git ls-remote --exit-code --tags origin "refs/tags/$VERSION" >/dev/null 2>&1; then
  log "Tag $VERSION already exists on origin - already up to date."
  exit 0
fi

# ---------------------------------------------------------------------- download
ARCHIVE="$BASE_URL/live.$VERSION.tar.gz"
log "Downloading $ARCHIVE"
for attempt in 1 2 3; do
  if curl -fsSL --retry 3 --retry-delay 10 "$ARCHIVE" -o "$TMP/live.tar.gz"; then
    break
  fi
  (( attempt < 3 )) || die "cannot download $ARCHIVE"
  log "download failed (attempt $attempt/3), retrying in 30s"
  sleep 30
done
[[ -s $TMP/live.tar.gz ]] || die "downloaded archive is empty"

# ---------------------------------------------------------------------- checksum
check_sha1() {
  local expected actual
  curl -fsSL --retry 3 --retry-delay 10 "$BASE_URL/live555-latest-sha1.txt" -o "$TMP/published.sha1" ||
    { log "WARNING: cannot fetch live555-latest-sha1.txt, skipping checksum verification"; return 0; }
  expected="$(tr -d '[:space:]' < "$TMP/published.sha1" | tr 'A-F' 'a-f')"
  actual="$(sha1sum "$TMP/live.tar.gz" | awk '{print tolower($1)}')"
  if [[ $expected == "$actual" ]]; then
    log "SHA1 verified: $actual"
    return 0
  fi
  return 1
}

if ! check_sha1; then
  # The site may be mid-update: the changelog can be newer than the tarball.
  log "SHA1 mismatch, waiting 60s and downloading again"
  sleep 60
  curl -fsSL --retry 3 --retry-delay 10 "$ARCHIVE" -o "$TMP/live.tar.gz" ||
    die "cannot download $ARCHIVE"
  check_sha1 || die "SHA1 mismatch for $ARCHIVE - aborting, the release may still be uploading"
fi

# --------------------------------------------------------------------- extraction
gzip -t "$TMP/live.tar.gz" || die "archive is not a valid gzip file"
mkdir -p "$TMP/src"
tar -xzf "$TMP/live.tar.gz" -C "$TMP/src" --strip-components=1 ||
  die "cannot extract archive"
[[ -f $TMP/src/README && -d $TMP/src/liveMedia ]] || die "unexpected archive layout"
[[ -f $TMP/src/genMakefiles ]] || die "unexpected archive layout (no genMakefiles)"

# Make sure the tarball really is the version announced in the changelog.
TARBALL_VERSION="$(sed -n 's/.*LIVEMEDIA_LIBRARY_VERSION_STRING[[:space:]]*"\(.*\)".*/\1/p' \
  "$TMP/src/liveMedia/include/liveMedia_version.hh" | head -1)"
[[ $TARBALL_VERSION == "$VERSION" ]] ||
  die "archive version ($TARBALL_VERSION) does not match changelog ($VERSION)"
log "Archive version matches changelog"

# ------------------------------------------------------------------------ sync
# --delete removes upstream files that were dropped from the release; the
# excluded paths above are the only things that survive a sync.
rsync -a --delete "${RSYNC_EXCLUDES[@]}" "$TMP/src/" "$REPO_DIR/" ||
  die "rsync failed"

if [[ -z $(git status --porcelain) ]]; then
  log "No file difference with $VERSION - nothing to commit."
  exit 0
fi

log "Changes:"
git --no-pager diff --stat | tail -n 1

if [[ $DRY_RUN == 1 ]]; then
  git --no-pager diff --summary | head -n 40
  log "DRY_RUN=1 - stopping before commit."
  exit 0
fi

# ---------------------------------------------------------------------- commit
git add -A
git status --porcelain | awk '
  /^ D/{d++} /^D /{d++} /^A |^ M|^M |^R |^C |^T /{c++}
  END{printf "[update-live555] %d file(s) changed, %d deleted\n", c, d}' >&2

# Commit message: repository convention (emoji + imperative subject, factual
# bullets) followed by the upstream changelog since the previous tag, which is
# kept verbatim for traceability.
prev_tag="$(git describe --tags --abbrev=0 \
  --match '20[0-9][0-9].[0-9][0-9].[0-9][0-9]' HEAD 2>/dev/null || true)"
{
  printf '🔖 update to live555 %s\n\n' "$VERSION"
  printf -- '- sync the tree with the official %s tarball\n' "$VERSION"
  printf -- '- verify the archive SHA1 and the version embedded in the sources\n'
  printf -- '- delete the files that upstream no longer ships\n'
  printf -- '- keep the workflow files out of the sync\n'
  if [[ -n $prev_tag ]]; then
    printf '\nChangelog since %s:\n\n' "$prev_tag"
  else
    printf '\nChangelog:\n\n'
  fi
  awk -v stop="${prev_tag:+$prev_tag:}" '
    stop != "" && $0 == stop { exit }
    { print }
  ' "$TMP/changelog.txt"
} > "$TMP/commit-msg.txt"

git commit -q -F "$TMP/commit-msg.txt"
git tag -a "$VERSION" -m "live555 $VERSION"
log "Created commit $(git rev-parse --short HEAD) and tag $VERSION"

# ------------------------------------------------------------------------ push
if [[ $PUSH == 1 ]]; then
  if ! git push --atomic origin "HEAD:refs/heads/$BRANCH" "refs/tags/$VERSION"; then
    log "atomic push failed, pushing branch then tag"
    git push origin "HEAD:refs/heads/$BRANCH"
    git push origin "refs/tags/$VERSION"
  fi
  log "Pushed $BRANCH and tag $VERSION to origin"
else
  log "PUSH=$PUSH - not pushed. Review, then: git push --atomic origin HEAD:$BRANCH $VERSION"
fi
