#!/bin/sh
# Test the rule "every line is built on exactly one Alpine release": on STABLE,
# or on PREVIOUS when the line is named in PREVIOUS_LINES (it does not build on
# STABLE). Runs the `pick` step of ci.yml as it is, with a fake alpine-bases.env.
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

awk '/^      - id: pick/{p=1} p&&/^        run: \|/{r=1;next} r&&/^  [a-z]/{exit} r{sub(/^          /,"");print}' \
    "$ROOT/.github/workflows/ci.yml" > "$T/pick.tpl"
[ -s "$T/pick.tpl" ] || { echo "FAIL no pick step in ci.yml"; exit 1; }
mkdir -p "$T/w/buildchain"
ln -s "$ROOT/packages" "$T/w/packages"

pick() { # <event> <STABLE> <PREVIOUS> <PREVIOUS_LINES>; outputs in $T/out
    printf 'STABLE=%s\nPREVIOUS=%s\nPREVIOUS_LINES="%s"\nEDGE=edge\n' "$2" "$3" "$4" > "$T/w/buildchain/alpine-bases.env"
    sed -e "s|\${{ github.event_name }}|$1|" -e 's|${{ github.ref }}|refs/heads/main|' -e 's|${{ github.event.inputs.tier }}||' "$T/pick.tpl" > "$T/pick.sh"
    : > "$T/out"
    (cd "$T/w" && GITHUB_OUTPUT="$T/out" bash -e "$T/pick.sh" > "$T/log" 2>&1)
}
lines_on() { sed -n 's/^matrix=//p' "$T/out" | jq -r --arg b "$1" '[.include[]|select(.alpine_version==$b)|.line]|unique|join(" ")'; }
out() { sed -n "s/^$1=//p" "$T/out"; }

pick schedule v3.25 "" "";          check "no older release: exit code" 0 $?
check "no older release: every line on STABLE" "1.6 1.8 16 18 20 22 22-cert 23 24 git" "$(lines_on v3.25)"
check "no older release: one publish base" '["v3.25"]' "$(out publish_bases)"

pick schedule v3.26 v3.25 "16 1.6"
check "listed lines are on PREVIOUS only" "1.6 16" "$(lines_on v3.25)"
check "all other lines are on STABLE only" "1.8 18 20 22 22-cert 23 24 git" "$(lines_on v3.26)"
check "both releases are published, STABLE first" '["v3.26","v3.25"]' "$(out publish_bases)"
check "line 14 follows STABLE" v3.26 "$(out frontier_base)"

pick schedule v3.26 v3.25 "14"
check "line 14 on PREVIOUS when listed" v3.25 "$(out frontier_base)"
check "line 14 on PREVIOUS is published" '["v3.26","v3.25"]' "$(out publish_bases)"

pick push v3.26 v3.25 "16"
check "nothing built on PREVIOUS in this run: not published" '["v3.26"]' "$(out publish_bases)"

pick schedule v3.26 v3.25 ""
check "PREVIOUS without PREVIOUS_LINES builds nothing" "" "$(lines_on v3.25)"

pick schedule v3.26 "" "16" && r=accepted || r=refused
check "PREVIOUS_LINES without PREVIOUS" refused "$r"
pick schedule v3.26 v3.25 "17" && r=accepted || r=refused
check "PREVIOUS_LINES with an unknown line" refused "$r"

# A new Alpine release moves every line; the old one is not kept by default.
mkdir -p "$T/bin" "$T/repo/buildchain"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/git"
printf '#!/bin/sh\n[ "$2" = list ] || echo https://example.invalid/pr/1\n' > "$T/bin/gh"
chmod +x "$T/bin/git" "$T/bin/gh"
printf 'STABLE=v3.25\nPREVIOUS=\nPREVIOUS_LINES=""\nEDGE=edge\n' > "$T/repo/buildchain/alpine-bases.env"
(cd "$T/repo" && PATH="$T/bin:$PATH" GITHUB_OUTPUT=/dev/null sh "$ROOT/scripts/open-alpine-bump-pr.sh" v3.26 v3.25 > "$T/bump.log" 2>&1)
# shellcheck disable=SC1091
check "bump: STABLE moves, no older release is kept" "v3.26||" "$(. "$T/repo/buildchain/alpine-bases.env"; echo "$STABLE|$PREVIOUS|$PREVIOUS_LINES")"

# discover-alpine has to try every line, or nobody learns which one needs PREVIOUS.
for d in "$ROOT"/packages/*/; do
    l=$(basename "$d")
    grep -qE "line: \"?$l\"?," "$ROOT/.github/workflows/discover-alpine.yml" && r=yes || r=no
    check "discover-alpine tries line $l" yes "$r"
done
exit "$fail"
