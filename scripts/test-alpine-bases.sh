#!/bin/sh
# Test that PREVIOUS in buildchain/alpine-bases.env may name several releases.
#
#   1. ci.yml turns STABLE + PREVIOUS into one publish base per release
#      (its PUBLISH_BASES line is taken from the workflow and run as it is);
#   2. open-alpine-bump-pr.sh keeps the older releases when a new one ships.
#
# Run: sh scripts/test-alpine-bases.sh   (exit 0 = all cases pass; needs jq)
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0

check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}

line=$(sed -n 's/^ *\(PUBLISH_BASES=\$(.*\)$/\1/p' "$ROOT/.github/workflows/ci.yml")
[ -n "$line" ] || { echo "FAIL no PUBLISH_BASES line in ci.yml"; exit 1; }
bases() { STABLE=$1 PREVIOUS=$2 bash -ec "$line"'; echo "$PUBLISH_BASES"'; }
check "no previous release"       '["v3.25"]'                 "$(bases v3.25 '')"
check "one previous release"      '["v3.25","v3.24"]'         "$(bases v3.25 v3.24)"
check "several previous releases" '["v3.25","v3.24","v3.23"]' "$(bases v3.25 'v3.24 v3.23')"

# The bump script edits the file in the current directory; git and gh are stubs.
mkdir -p "$T/bin" "$T/repo/buildchain"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/git"
printf '#!/bin/sh\n[ "$2" = list ] || echo https://example.invalid/pr/1\n' > "$T/bin/gh"
chmod +x "$T/bin/git" "$T/bin/gh"
bump() { # <PREVIOUS line before the bump>: prints "STABLE|PREVIOUS" after it
    printf 'STABLE=v3.25\n%s\nEDGE=edge\n' "$1" > "$T/repo/buildchain/alpine-bases.env"
    (cd "$T/repo" && PATH="$T/bin:$PATH" GITHUB_OUTPUT=/dev/null \
        sh "$ROOT/scripts/open-alpine-bump-pr.sh" v3.26 v3.25 > "$T/bump.log" 2>&1) || { cat "$T/bump.log"; return; }
    # Unquoted PREVIOUS: collapses the spaces between the releases.
    # shellcheck disable=SC1091,SC2086
    (. "$T/repo/buildchain/alpine-bases.env" && echo "$STABLE|"$PREVIOUS)
}
check "bump keeps several releases" 'v3.26|v3.25 v3.24 v3.23' "$(bump 'PREVIOUS="v3.24 v3.23"')"
check "bump keeps one release"      'v3.26|v3.25 v3.24'       "$(bump 'PREVIOUS=v3.24')"
check "bump with no older release"  'v3.26|v3.25'             "$(bump 'PREVIOUS=')"

exit "$fail"
