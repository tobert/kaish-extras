#!/usr/bin/env bash
# Build and test the two tool crates against the low end of the kaish range.
#
# Usage: scripts/test-low-end.sh
#
# `kaish-web` requires the newer minor, so this removes it from the workspace,
# moves every kaish crate in Cargo.lock down to LOW, fails unless exactly that
# one version of each is left, and runs the tool crates' tests. Cargo.toml and
# Cargo.lock are restored on exit.
set -euo pipefail
cd "$(dirname "$0")/.."

LOW=0.19.0

backup=$(mktemp -d)
cp Cargo.toml Cargo.lock "$backup/"
trap 'cp "$backup/Cargo.toml" "$backup/Cargo.lock" .; rm -rf "$backup"' EXIT

sed -i 's#"crates/kaish-web", ##' Cargo.toml
if grep -q '^members.*crates/kaish-web' Cargo.toml; then
    echo "error: could not remove kaish-web from the workspace members" >&2
    exit 1
fi

# The kernel goes first: it pulls in LOW copies of kaish-tool-api and
# kaish-types, and the tool crates then move onto those copies.
cargo update -p kaish-kernel --precise "$LOW"
for crate in kaish-tool-api kaish-types; do
    if cargo pkgid "$crate" >/dev/null 2>&1; then
        cargo update -p "$crate" --precise "$LOW"
    else
        # Two versions are locked, so the name alone is ambiguous.
        newer=$(awk -v name="\"$crate\"" -v low="\"$LOW\"" \
            '$1 == "name" { hit = ($3 == name) } hit && $1 == "version" && $3 != low { gsub(/"/, "", $3); print $3 }' Cargo.lock)
        cargo update -p "$crate@$newer" --precise "$LOW"
    fi
done

found=$(awk '$1 == "name" { name = $3; hit = (name ~ /^"kaish-/ && name !~ /^"kaish-tools-/) }
    hit && $1 == "version" { print name, $3; hit = 0 }' Cargo.lock)
echo "$found"
if echo "$found" | grep -qv "\"$LOW\"\$"; then
    echo "error: a kaish crate did not resolve to $LOW" >&2
    exit 1
fi

cargo test --locked -p kaish-tools-git
cargo test --locked -p kaish-tools-git --no-default-features
cargo test --locked -p kaish-tools-git --features commit
cargo test --locked -p kaish-tools-curl
