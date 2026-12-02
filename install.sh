#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
# GitHub release installer. No sudo or user configuration.
set -eu

progress() {
    if [ "${JEEVES_INSTALL_QUIET:-}" != 1 ]; then printf '%s\n' "$*" >&2 || :; fi
}

fail() {
    printf 'jeeves install: %s\n' "$*" >&2
    exit 1
}

[ "$#" -le 1 ] || fail 'usage: install.sh [vMAJOR.MINOR.PATCH]'
case "$(uname -s):$(uname -m)" in
    Darwin:arm64|Darwin:aarch64) ;;
    *) fail 'Jeeves requires Apple Silicon macOS. Intel macOS and Linux are not supported.' ;;
esac

export GH_PROMPT_DISABLED=1 GH_HOST=github.com
public_get() {
    curl --disable --proto '=https' --proto-redir '=https' --connect-timeout 5 --max-time 180 -fL "$@"
}
public_download() {
    if [ -t 2 ] && [ "${JEEVES_INSTALL_QUIET:-}" != 1 ]; then
        public_get --progress-bar "$@"
    else
        public_get -s "$@" 2>/dev/null
    fi
}
access='For a private repository, run gh auth login and check that your account has read access.'
repo=${JEEVES_REPO:-unravel-team/jeeves}
base=https://github.com/$repo/releases
case $repo in -*|*..*|*[!A-Za-z0-9_./-]*|*/*/*|/*|*/) fail 'Expected JEEVES_REPO=owner/repository.' ;; */*) ;; *) fail 'Expected JEEVES_REPO=owner/repository.' ;; esac
api="repos/$repo/releases"
# A plugin release can own GitHub's "latest" pointer. Read published release
# tags instead. Use the same filter for public HTTPS and authenticated gh.
published='.[] | select(.draft == false and .prerelease == false) | .tag_name'
public_tags() {
    page=1
    while :; do
        data=$(public_get -s --max-filesize 16777216 -o - "https://api.github.com/$api?per_page=100&page=$page") || return 1
        count=$(printf '%s' "$data" | jq -er 'arrays | length') || return 1
        printf '%s' "$data" | jq -r "$published" || return 1
        [ "$count" -eq 100 ] || break
        page=$((page + 1))
    done
}
highest_core() {
    # Compare by length then digits, without converting unbounded versions to floats.
    LC_ALL=C awk -F. '/^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/ {
        tag=$0; sub(/^v/, "", $1)
        for (i=1;i<=3;i++) {
            if (length($i)!=length(best[i])) { wins=length($i)>length(best[i]); break }
            if ("v"$i!="v"best[i]) { wins=("v"$i>"v"best[i]); break }
        }
        if (wins) { selected=tag; for (i=1;i<=3;i++) best[i]=$i }
    } END { print selected }'
}
mode=${1:-}
if [ -n "$mode" ] && [ "$mode" != --latest ]; then
    tag=${mode#--metadata=}
else
    progress 'Checking for updates...'
    if ! tags=$(public_tags 2>/dev/null); then
        progress 'Checking for updates with gh api...'
        tags=$(gh api --paginate "$api?per_page=100" --jq "$published" 2>/dev/null) || fail "Cannot find the latest release. $access"
    fi
    tag=$(printf '%s\n' "$tags" | highest_core)
    [ -n "$tag" ] || fail "Cannot find the latest release. $access"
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
if [ "$mode" = --latest ]; then printf '%s\n' "$tag"; exit 0; fi
if [ "$mode" = "--metadata=$tag" ]; then
    progress "Fetching release notes for $tag..."
    if metadata=$(public_get -s --max-time 5 --max-filesize 2097152 -o - "https://api.github.com/$api/tags/$tag" 2>/dev/null); then
        printf '%s\n' "$metadata"
    else
        progress 'Fetching release notes with gh api...'
        exec gh api "$api/tags/$tag" 2>/dev/null
    fi
    exit 0
fi
asset=jeeves-${version}-darwin_arm64.tar.gz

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
    progress "Downloading $file..."
    if ! public_download -o "$work/$file" "$base/download/$tag/$file"; then
        progress "Downloading $file with gh api..."
        id=$(gh api "$api/tags/$tag" --jq ".assets[] | select(.name == \"$file\") | .id" 2>/dev/null) || fail "Cannot download $file. $access"
        case $id in ''|*[!0-9]*) fail "No unique asset ID for $file." ;; esac
        gh api -H 'Accept: application/octet-stream' "$api/assets/$id" > "$work/$file" || fail "Cannot download $file. $access"
    fi
done
progress "Verifying SHA-256 for $asset..."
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

progress "Installing jeeves..."
bindir=${BINDIR:-$HOME/.local/bin}
mkdir -p "$bindir"
staged=$(mktemp -d "$bindir/.jeeves.XXXXXXXX")
[ ! -d "$bindir/jeeves" ] || fail "Destination is a directory: $bindir/jeeves"
tar -xOzf "$work/$asset" jeeves > "$staged/jeeves" || fail "Cannot extract jeeves."
[ -s "$staged/jeeves" ] || fail "Missing executable: jeeves."
chmod 0755 "$staged/jeeves"
mv -f "$staged/jeeves" "$bindir/jeeves"
for name in jeeves-spring-clean jeeves-session-learning; do
    if [ -e "$bindir/$name" ] || [ -L "$bindir/$name" ]; then
        printf 'Review legacy helper: %s (left unchanged)\n' "$bindir/$name" >&2
    fi
done
printf 'Installed %s in %s\nTo install the bundled agent guides, run: jeeves skill setup\n' "$tag" "$bindir"
case :${PATH:-}: in
    *:"$bindir":*) ;;
    *) printf 'Warning: %s is not on PATH. Add it to your shell PATH before using jeeves.\n' "$bindir" >&2 ;;
esac
