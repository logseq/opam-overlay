#!/bin/sh
# Build sqlite3 for aarch64-pc-windows (MSVC) from the amalgamation and emit a
# pkg-config file, so that conf-sqlite3 (overlay variant) and the sqlite3 opam
# package can find it. Meant to run in a cygwin bash with the MSVC arm64
# environment already active (e.g. after msvs-promote-path or vcvars arm64).
#
# Usage: build-sqlite3-msvc.sh <install-prefix>
# Produces: $prefix/lib/sqlite3.lib + sqlite3.dll, $prefix/include/sqlite3.h,
#           $prefix/lib/pkgconfig/sqlite3.pc
set -eu

prefix="$1"
SQLITE_VERSION=3500400
SQLITE_SHA256=verify-at-integration-time
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cd "$work"
curl -fsSL -o sqlite.zip "https://sqlite.org/2025/sqlite-amalgamation-${SQLITE_VERSION}.zip"
python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall()' sqlite.zip
cd "sqlite-amalgamation-${SQLITE_VERSION}"

# JSON1/FTS5 are mandatory for Logseq (blocks_fts + json_each); the upstream
# prebuilt DLLs lack them which is why this build exists at all.
CFLAGS="-O2 -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_JSON1 -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_COLUMN_METADATA"

# clang-cl is the ocaml-arm64 toolchain driver; use it for ABI consistency.
# Build the DLL with its import library.
clang-cl --target=aarch64-pc-windows-msvc $CFLAGS -LD sqlite3.c -Fesqlite3.dll -link -implib:sqlite3.lib
# Static-ish convenience object for the shell tool is unnecessary for opam.

mkdir -p "$prefix/lib" "$prefix/include" "$prefix/bin" "$prefix/lib/pkgconfig"
cp sqlite3.dll "$prefix/bin/"
cp sqlite3.lib "$prefix/lib/"
cp sqlite3.h sqlite3ext.h "$prefix/include/"

# pkg-config file consumed by conf-sqlite3/sqlite3 opam builds
cat > "$prefix/lib/pkgconfig/sqlite3.pc" <<PCEOF
prefix=$prefix
exec_prefix=\${prefix}
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: SQLite
Description: SQL database engine (arm64 MSVC build)
Version: 3.50.4
Libs: -L\${libdir} -lsqlite3
Cflags: -I\${includedir}
PCEOF

echo "sqlite3 arm64 installed to $prefix"
