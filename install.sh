#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
# Public GitHub release installer. No sudo or user configuration.
set -eu

fail() {
    printf 'jeeves install: %s\n' "$*" >&2
    exit 1
}

[ "$#" -le 1 ] || fail 'usage: install.sh [vMAJOR.MINOR.PATCH]'
case $(uname -s) in
    Darwin) os=darwin ;;
    *) fail 'Jeeves supports macOS only (Apple Silicon or Intel). Linux and other systems are not supported.' ;;
esac
case $(uname -m) in
    arm64|aarch64) arch=arm64 ;;
    x86_64|amd64) arch=amd64 ;;
    *) fail 'Supported architectures: arm64 and amd64 (x86_64).' ;;
esac

command -v curl >/dev/null 2>&1 || fail 'curl is required for HTTPS downloads.'
repo=${JEEVES_REPO:-unravel-team/jeeves}
base=https://github.com/$repo/releases
if [ "$#" -eq 1 ]; then
    tag=$1
else
    latest=$(curl --proto '=https' --proto-redir '=https' -fsSL -o /dev/null -w '%{url_effective}' "$base/latest") || fail 'Cannot find the latest release.'
    case $latest in "$base/tag/"*) tag=${latest##*/} ;; *) fail 'Cannot find the latest release tag.' ;; esac
fi
case $tag in
    v[0-9]*.[0-9]*.[0-9]*) ;;
    *) fail 'Expected a release tag such as v0.2.123.' ;;
esac
version=${tag#v}
case $version in
    *[!0-9.]*|*..*|*.) fail 'Release tags must contain v followed by three numeric parts.' ;;
esac
[ "$(printf '%s' "$version" | awk -F. '{print NF}')" -eq 3 ] || fail 'Release tags must contain v followed by three numeric parts.'
asset=jeeves_${version}_${os}_${arch}.tar.gz

[ -n "${HOME:-}" ] || fail 'HOME is not set.'
if command -v sha256sum >/dev/null 2>&1; then
    hash_tool=sha256sum
elif command -v shasum >/dev/null 2>&1; then
    hash_tool=shasum
else
    fail 'SHA-256 verification requires sha256sum or shasum.'
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/jeeves-install.XXXXXXXX") || fail 'Cannot create a temporary directory.'
staged=
cleanup() {
    rm -rf "$work"
    if [ -n "$staged" ]; then rm -rf "$staged"; fi
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

for file in "$asset" SHA256SUMS; do
    curl --proto '=https' --proto-redir '=https' -fsSL -o "$work/$file" "$base/download/$tag/$file" || fail "Cannot download $file for $tag."
done
expected=$(awk -v asset="$asset" '$2 == asset {print $1; count++} END {if (count != 1) exit 1}' "$work/SHA256SUMS") || fail "Missing or duplicate checksum for $asset."
[ "${#expected}" -eq 64 ] || fail 'Invalid SHA-256 checksum.'
case $expected in *[!0-9a-f]*) fail 'Invalid SHA-256 checksum.' ;; esac
if [ "$hash_tool" = sha256sum ]; then
    actual=$(sha256sum "$work/$asset")
else
    actual=$(shasum -a 256 "$work/$asset")
fi
actual=${actual%% *}
[ "$actual" = "$expected" ] || fail "SHA-256 mismatch for $asset. Nothing was installed."

commands='jeeves jeeves-spring-clean jeeves-session-learning'
bindir=$HOME/.local/bin
mkdir -p "$bindir"
staged=$(mktemp -d "$bindir/.jeeves.XXXXXXXX")
for name in $commands; do
    tar -xOzf "$work/$asset" "$name" > "$staged/$name" || fail "Cannot extract $name."
    [ -s "$staged/$name" ] || fail "Missing executable: $name."
    chmod 0755 "$staged/$name"
done
for name in $commands; do
    mv -f "$staged/$name" "$bindir/$name"
done
printf 'Installed %s in %s\n' "$tag" "$bindir"
case :${PATH:-}: in
    *:"$bindir":*) ;;
    *) printf 'Warning: %s is not on PATH. Add it to your shell PATH before using jeeves.\n' "$bindir" >&2 ;;
esac
