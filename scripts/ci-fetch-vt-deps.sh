#!/bin/sh
# Populate Zig's package cache before a clean CI build. curl can retry a
# stalled mirror download. Zig still computes each pinned package hash.
set -eu
cd vendor/ghostty
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fetch() {
    name=$1
    manifest=$2
    url=$(awk -v dep=".$name" '$1 == dep { found=1 }
        found && $1 == ".url" { split($3, field, "\""); print field[2]; exit }' "$manifest")
    expected=$(awk -F '"' -v url="$url" '$2 == url { found=1 }
        found && /\.hash = / { print $2; exit }' "$manifest")
    test -n "$url" && test -n "$expected" || { echo "Missing $name in $manifest" >&2; exit 1; }
    echo "Fetching $name"
    curl -fsSL --retry 3 --connect-timeout 15 --max-time 90 -o "$tmp/$name.tar.gz" "$url"
    # Zig 0.17's local archive cache can retain a second top-level folder.
    # Fetch the package root so the next build sees the same tree we verify.
    mkdir "$tmp/$name"
    tar -xzf "$tmp/$name.tar.gz" --strip-components 1 -C "$tmp/$name"
    actual=$(zig fetch "$tmp/$name")
    test "$actual" = "$expected" || { echo "Unexpected Zig hash for $name" >&2; exit 1; }
}

fetch uucode build.zig.zon
fetch aro build.zig.zon
fetch translate_c pkg/translate-c/build.zig.zon
fetch highway pkg/highway/build.zig.zon
fetch wuffs pkg/wuffs/build.zig.zon
