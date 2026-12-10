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
#   OPENSSL_PREFIX  OpenSSL prefix for the macOS config
#   STRIP           "1" = strip binaries and libraries (default: 0)
#
# CI-only configs (never committed) are generated for MinGW cross-compilation
# and for macOS, because the upstream config files hard-code legacy paths.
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

cd "$(git rev-parse --show-toplevel)"

# ----------------------------------------------------------- CI-only configs
case "$CONFIG" in
  mingw-ci)
    # Upstream config.mingw links against OpenSSL and has no O2; we build the
    # static library + console tools without OpenSSL, as upstream supports.
    sed -e 's/-lws2_32 -lssl -lcrypto/-lws2_32/' \
        -e 's/-O -DSOCKLEN_T=int/-O2 -DNO_OPENSSL=1 -DSOCKLEN_T=int/' \
        config.mingw > config.mingw-ci
    ;;
  macosx-ci)
    : "${OPENSSL_PREFIX:=/usr/local/opt/openssl@3}"
    # Same flags as config.macosx-bigsur, but with $(ar) instead of the Apple
    # libtool call upstream uses, so the archive is checked and reproducible.
    cat > config.macosx-ci <<EOF
COMPILE_OPTS =		\$(INCLUDES) -I${OPENSSL_PREFIX}/include -I. -O2 -DBSD=1 -DSOCKLEN_T=socklen_t -DHAVE_SOCKADDR_LEN=1 -DTIME_BASE=int -DNEED_XLOCALE_H=1 -fPIC
C =			c
C_COMPILER =		\$(CC)
C_FLAGS =		\$(COMPILE_OPTS) \$(CPPFLAGS) \$(CFLAGS)
CPP =			cpp
CPLUSPLUS_COMPILER =	\$(CXX)
CPLUSPLUS_FLAGS =	\$(COMPILE_OPTS) -std=c++20 -Wall \$(CPPFLAGS) \$(CXXFLAGS)
OBJ =			o
LINK =			\$(CXX) -o
LINK_OPTS =		-L.
CONSOLE_LINK_OPTS =	\$(LINK_OPTS) -L${OPENSSL_PREFIX}/lib
LIBRARY_LINK =		ar cr
LIBRARY_LINK_OPTS =
LIB_SUFFIX =		a
LIBS_FOR_CONSOLE_APPLICATION = -lssl -lcrypto
LIBS_FOR_GUI_APPLICATION =
EXE =
EOF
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
  macosx-ci)
    MAKE_ARGS+=(CC=clang CXX=clang++)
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

This software is licensed under the LGPL; see COPYING and COPYING.LESSER.
Sources for this build: https://github.com/${GITHUB_REPOSITORY:-greenjava/live555}/tree/$VERSION
EOF
rm -rf "$DIST/stage"

if [[ $STRIP == 1 ]]; then
  find "$PKG/bin" -type f -exec strip {} + 2>/dev/null || true
  find "$PKG/lib" -type f \( -name '*.a' -o -name '*.so*' -o -name '*.dylib' \) \
    -exec strip {} + 2>/dev/null || true
fi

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
