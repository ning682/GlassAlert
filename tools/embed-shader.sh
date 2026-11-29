#!/bin/sh
# Turns Sources/YuGlassAlert.metal into Sources/YuGlassAlertShaderSource.h so the
# tweak carries its shader (Metal refuses .metal files outside a build target).
set -eu
cd "$(dirname "$0")/.."

src="Sources/YuGlassAlert.metal"
out="Sources/YuGlassAlertShaderSource.h"

{
    printf '// Generated from %s by tools/embed-shader.sh. Do not edit.\n' "$src"
    printf '#pragma once\n\nstatic const char *kYuGlassAlertShaderSource =\n'
    sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/^/    "/' -e 's/$/\\n"/' "$src"
    printf ';\n'
} > "$out.tmp"

mv "$out.tmp" "$out"
printf 'wrote %s (%s bytes)\n' "$out" "$(wc -c < "$out")"