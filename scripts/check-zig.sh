#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
set -eu

required=$(awk '/^[[:space:]]*\.minimum_zig_version[[:space:]]*=/ { split($0, parts, "\""); print parts[2]; exit }' build.zig.zon)
if [ -z "$required" ]; then
    echo "Cannot read minimum_zig_version from build.zig.zon." >&2
    exit 2
fi
found=$(zig version 2>/dev/null) || found=missing
# Compare numeric release components; same-base development builds are accepted.
if ! awk -v found="$found" -v required="$required" 'BEGIN {
    if (found !~ /^[0-9]+\.[0-9]+\.[0-9]+([-+].*)?$/) exit 1
    split(found, actual, /[.+-]/)
    split(required, minimum, /[.+-]/)
    for (i = 1; i <= 3; i++) {
        if (actual[i] + 0 > minimum[i] + 0) exit 0
        if (actual[i] + 0 < minimum[i] + 0) exit 1
    }
}' ; then
    echo "Zig $found found; required >= $required. Install or upgrade Zig (brew upgrade zig)." >&2
    exit 2
fi
