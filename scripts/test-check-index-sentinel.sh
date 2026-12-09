#!/bin/sh
# Fixture test for scripts/check-index-sentinel.sh.
#
# Why the checker exists: Cloudsmith's APKINDEX ends with no trailing newline
# and apk-tools 3.0.11 silently drops the LAST record of such an index. Records
# are sorted by name, then version descending, so without a sentinel the hidden
# record is a real package (asterisk-srtp 14.7.8-r1 on x86_64, 2026-12-09).
# The checker passes when every arch index either ends with a newline or ends
# with the sentinel record.
# Exit codes: 0 = every present index is safe; 1 = a real package is hidden
# (or no index at all); 2 = an index could not be fetched or read (an arch is
# skipped only when its index is truly absent: HTTP 404 or file not found).
#
# Run: sh scripts/test-check-index-sentinel.sh   (exit 0 = all cases pass)
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
CHECK="$HERE/check-index-sentinel.sh"
SENTINEL=zzz-apkindex-sentinel
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

fail=0
pass_count=0

# rec <name> <version>: one APKINDEX record, no trailing blank line
rec() { printf 'C:Q1fake%s=\nP:%s\nV:%s\nA:x86_64\nS:1\nI:1\nT:t\nU:u\nL:MIT\n' "$1$2" "$1" "$2"; }

# mkindex <dist> <arch> <mode>: mode = bad | sentinel | newline
mkindex() {
    d="$T/$1/main/$2"
    mkdir -p "$d" "$T/w"
    case "$3" in
        bad)      { rec asterisk 14.7.8-r1; printf '\n'; rec asterisk-srtp 14.7.8-r1; } | head -c -1 > "$T/w/APKINDEX" ;;
        sentinel) { rec asterisk-srtp 14.7.8-r1; printf '\n'; rec "$SENTINEL" 1-r0; } | head -c -1 > "$T/w/APKINDEX" ;;
        newline)  { rec asterisk 14.7.8-r1; printf '\n'; rec asterisk-srtp 14.7.8-r1; printf '\n'; } > "$T/w/APKINDEX" ;;
    esac
    (cd "$T/w" && tar -czf "$d/APKINDEX.tar.gz" APKINDEX)
}

# expect <case name> <expected exit> <dist> [text that must appear in output]
expect() {
    name=$1 want=$2 dist=$3 needle=${4:-}
    out=$(INDEX_BASE="file://$T" SENTINEL_NAME="$SENTINEL" ARCHES="x86_64 aarch64 armv7 armhf" \
          sh "$CHECK" "$dist" 2>&1)
    got=$?
    if [ "$got" -ne "$want" ]; then
        echo "FAIL [$name]: exit $got, want $want"; echo "$out" | sed 's/^/    /'; fail=1; return
    fi
    if [ -n "$needle" ] && ! printf '%s' "$out" | grep -q -- "$needle"; then
        echo "FAIL [$name]: output lacks '$needle'"; echo "$out" | sed 's/^/    /'; fail=1; return
    fi
    echo "ok   [$name]"; pass_count=$((pass_count + 1))
}

[ -f "$CHECK" ] || { echo "FAIL: $CHECK does not exist"; exit 1; }

# 1. last record is a real package and no trailing newline -> hidden package
mkindex d1 x86_64 bad
expect "real package last, no newline" 1 d1 "x86_64"
expect "names the hidden package"     1 d1 "asterisk-srtp"

# 2. sentinel is the last record -> the dropped record is harmless
mkindex d2 x86_64 sentinel
expect "sentinel last" 0 d2

# 3. index ends with a newline -> nothing is dropped, no sentinel needed
mkindex d3 x86_64 newline
expect "trailing newline" 0 d3

# 4. arches without an index are skipped
mkindex d4 x86_64 sentinel
mkindex d4 aarch64 sentinel
expect "missing arches skipped" 0 d4

# 5. no index on any arch -> cannot vouch for the distribution
mkdir -p "$T/d5"
expect "no index at all" 1 d5

# 6. one good arch and one bad arch -> fail, naming the bad arch
mkindex d6 x86_64 sentinel
mkindex d6 aarch64 bad
expect "one bad arch fails" 1 d6 "aarch64"

# 7. every arch has the sentinel last
for a in x86_64 aarch64 armv7 armhf; do mkindex d7 "$a" sentinel; done
expect "all four arches good" 0 d7

# 8. an index that exists but cannot be read is a fetch error (exit 2), not a
#    missing arch: it must not be skipped, and the workflow must not push the
#    sentinel on it (it pushes only on exit 1).
mkindex d8 x86_64 sentinel
mkdir -p "$T/d8/main/aarch64" && printf 'not a tarball' > "$T/d8/main/aarch64/APKINDEX.tar.gz"
expect "unreadable index is exit 2" 2 d8 "aarch64"

[ "$fail" -eq 0 ] && echo "all $pass_count cases passed" && exit 0
exit 1
