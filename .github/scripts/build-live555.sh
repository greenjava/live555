#!/usr/bin/env bash
#
# Builds live555 for one platform and packages the result:
#
#   live555-<version>-<label>/
#     bin/     live555MediaServer, live555ProxyServer, live555HLSProxy, testProgs
#     include/ public headers (liveMedia, groupsock, UsageEnvironment, ...)
#     lib/     static or shared libraries
#     COPYING, COPYING.LESSER, README
#
# Usage: build-live555.sh <label> <config> [tar.gz|zip]
#
# Environment variables:
#   VERSION         release version (required)
#   DIST            output directory (default: ./dist)
#   JOBS            parallel jobs (default: nproc)
#   STRIP           "1" = strip binaries and libraries (default: 0)
#
# A CI-only config (never committed) is generated for MinGW cross-compilation,
# because the upstream config.mingw hard-codes OpenSSL and legacy options.
#
set -Eeuo pipefail

LABEL="${1:?usage: build-live555.sh <label> <config> [tar.gz|zip]}"
CONFIG="${2:?usage: build-live555.sh <label> <config> [tar.gz|zip]}"
FORMAT="${3:-tar.gz}"
VERSION="${VERSION:?VERSION must be set}"
DIST="${DIST:-$PWD/dist}"
JOBS="${JOBS:-$( (nproc 2>/dev/null || sysctl -n hw.ncpu) )}"
STRIP="${STRIP:-0}"

log() { printf '[build] %s\n' "$*"; }
die() { printf '[build] ERROR: %s\n' "$*" >&2; exit 1; }

if top="$(git rev-parse --show-toplevel 2>/dev/null)"; then
  cd "$top"
fi

# ----------------------------------------------------------- CI-only configs
case "$CONFIG" in
  mingw-ci)
    # Upstream config.mingw links against OpenSSL, has no O2, does not define
    # NO_GETIFADDRS (ifaddrs.h does not exist on Windows), builds the libraries
    # with "ld -r" (a single object instead of a usable archive), and relies on
    # that to hide a static link-order issue: groupsock defines a symbol used by
    # BasicUsageEnvironment, which is linked afterwards. Real archives plus a
    # link group keep "-lliveMedia" usable and the link order irrelevant.
    sed -e 's/-lws2_32 -lssl -lcrypto/-lws2_32 -Wl,--end-group/' \
        -e 's/-O -DSOCKLEN_T=int/-O2 -DNO_OPENSSL=1 -DNO_GETIFADDRS=1 -DSOCKLEN_T=int/' \
        -e 's|^CONSOLE_LINK_OPTS =.*|CONSOLE_LINK_OPTS =\t$(LINK_OPTS) -Wl,--start-group|' \
        -e 's|^LIBRARY_LINK =.*|LIBRARY_LINK =\t\tx86_64-w64-mingw32-ar crs |' \
        -e 's|^LIBRARY_LINK_OPTS =.*|LIBRARY_LINK_OPTS =|' \
        config.mingw > config.mingw-ci
    ;;
esac

[[ -f "config.$CONFIG" ]] || die "no such config: config.$CONFIG"

# ------------------------------------------------------------------- compile
log "Building $VERSION for $LABEL (config.$CONFIG)"
./genMakefiles "$CONFIG"

MAKE_ARGS=(-j"$JOBS")
case "$CONFIG" in
  mingw-ci)
    MAKE_ARGS+=(
      CC=x86_64-w64-mingw32-gcc
      CXX=x86_64-w64-mingw32-g++
      LD=x86_64-w64-mingw32-ld
    )
    ;;
esac

make "${MAKE_ARGS[@]}"

# ------------------------------------------------------------------- install
rm -rf "$DIST/stage"
make install DESTDIR="$DIST/stage" PREFIX=/usr

PKG="$DIST/live555-$VERSION-$LABEL"
rm -rf "$PKG"
mkdir -p "$PKG"
cp -a "$DIST/stage/usr/include" "$PKG/include"
cp -a "$DIST/stage/usr/lib" "$PKG/lib"
cp -a "$DIST/stage/usr/bin" "$PKG/bin"
cp COPYING COPYING.LESSER README "$PKG/"
cat > "$PKG/README.release" <<EOF
live555 $VERSION - $LABEL
$(printf '=%.0s' $(seq 1 40))

Built from the official release tarball published on
https://download.live555.com/ by the repository CI.

Layout:
  bin/      server and test programs
  include/  public headers
  lib/      static or shared libraries

Shared library builds only: point the loader at the bundled libraries, e.g.
  export LD_LIBRARY_PATH="\$(dirname "\$(readlink -f "\$0")")/../lib:\$LD_LIBRARY_PATH"
EOF

if [[ $LABEL == windows-* ]]; then
  cat >> "$PKG/README.release" <<'EOF'

Windows (MinGW cross-compilation):
  - built without OpenSSL: compile against these headers with -DNO_OPENSSL=1
  - link the static libraries as a group so that the order does not matter:
      x86_64-w64-mingw32-g++ app.cpp -DNO_OPENSSL=1 \
        -Iinclude/liveMedia -Iinclude/groupsock \
        -Iinclude/UsageEnvironment -Iinclude/BasicUsageEnvironment \
        -Llib -Wl,--start-group -lliveMedia -lgroupsock \
        -lBasicUsageEnvironment -lUsageEnvironment -Wl,--end-group -lws2_32
EOF
fi

cat >> "$PKG/README.release" <<EOF

This software is licensed under the LGPL; see COPYING and COPYING.LESSER.
Sources for this build: https://github.com/${GITHUB_REPOSITORY:-greenjava/live555}/tree/$VERSION
EOF
rm -rf "$DIST/stage"

if [[ $STRIP == 1 ]]; then
  STRIP_CMD=strip
  [[ $CONFIG == mingw-ci ]] && STRIP_CMD=x86_64-w64-mingw32-strip
  # Only executables: stripping a COFF archive removes the symbol table of its
  # members, which makes the library impossible to link against.
  find "$PKG/bin" -type f -exec "$STRIP_CMD" {} + 2>/dev/null || true
fi

# Make sure every archive has a symbol index, so that "-lliveMedia" works.
RANLIB=ranlib
[[ $CONFIG == mingw-ci ]] && RANLIB=x86_64-w64-mingw32-ranlib
find "$PKG/lib" -type f -name '*.a' -exec "$RANLIB" {} + 2>/dev/null || true

log "Packaged $(find "$PKG" -type f | wc -l) files"

# ------------------------------------------------------------------- archive
ARCHIVE="live555-$VERSION-$LABEL.$FORMAT"
rm -f "$DIST/$ARCHIVE"
case "$FORMAT" in
  tar.gz) tar -czf "$DIST/$ARCHIVE" -C "$DIST" "live555-$VERSION-$LABEL" ;;
  zip)    (cd "$DIST" && zip -qry "$ARCHIVE" "live555-$VERSION-$LABEL") ;;
  *)      die "unsupported archive format: $FORMAT" ;;
esac

log "Created dist/$ARCHIVE"
ls -l "$DIST/$ARCHIVE"
