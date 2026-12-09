#!/bin/sh
# Check that the published APKINDEX is not hiding its last record.
#
# Why: Cloudsmith generates APKINDEX.tar.gz WITHOUT a trailing newline and
# apk-tools 3 (3.0.9 and 3.0.11) silently drops the LAST record of such an index. Records
# are sorted by package name ascending, then version descending, so the
# hidden record is the lowest version of the alphabetically last name
# (asterisk-srtp 14.7.8-r1 on 2026-12-09). The fix is a sentinel package
# (zzz-apkindex-sentinel) that sorts after every asterisk-* name and absorbs
# the drop; _publish.yml pushes it once per distribution when this checker
# says it is missing.
#
# An arch index is SAFE when it ends with a newline (apk keeps the last
# record), or when the record apk would drop is the sentinel. An arch whose
# index is truly absent (HTTP 404 / file not found) is skipped.
# Exit codes: 0 = every present index is safe; 1 = a real package is hidden
# (or no index at all); 2 = an index could not be fetched or read (wins over 1).
#
# Usage: check-index-sentinel.sh <distribution>   (e.g. v3.25, v3.24, edge)
# Env: INDEX_BASE (default the public Cloudsmith repo), SENTINEL_NAME,
#      ARCHES (default "x86_64 aarch64 armv7 armhf").
set -u

if [ $# -ne 1 ]; then
    echo "usage: ${0##*/} <distribution>   (e.g. v3.25, v3.24, edge)" >&2
    exit 2
fi
dist=$1
INDEX_BASE="${INDEX_BASE:-https://dl.cloudsmith.io/public/asterisk/alpine/alpine}"
SENTINEL_NAME="${SENTINEL_NAME:-zzz-apkindex-sentinel}"
# Intended word splitting: ARCHES is a whitespace-separated arch list.
# shellcheck disable=SC2086
ARCHES="${ARCHES:-x86_64 aarch64 armv7 armhf}"

tmpdir=$(mktemp -d) || exit 2
trap 'rm -rf "$tmpdir"' EXIT INT TERM

had_index=0
had_hidden=0
had_error=0

for arch in $ARCHES; do
    url="$INDEX_BASE/$dist/main/$arch/APKINDEX.tar.gz"
    tarball="$tmpdir/APKINDEX-$arch.tar.gz"

    case "$url" in
        file://*)
            path=${url#file://}
            # file:// cannot report 404: a nonexistent file is the "absent"
            # case; an existing-but-unreadable file is an error.
            if [ ! -e "$path" ]; then
                echo "$arch: no index at $url - skipping"
                continue
            fi
            rc=0
            cp "$path" "$tarball" 2>/dev/null || rc=$?
            if [ "$rc" -ne 0 ]; then
                echo "$arch: cannot read $url" >&2
                had_error=1
                continue
            fi
            ;;
        *)
            # -f fails on HTTP >= 400; -w reports the code so a 404 can be
            # told apart from any other failure (which is retried first).
            rc=0
            code=$(curl -fsSL --retry 5 --retry-delay 2 --connect-timeout 15 \
                        -o "$tarball" -w '%{http_code}' "$url" 2>/dev/null) || rc=$?
            if [ "$rc" -ne 0 ]; then
                if [ "$code" = "404" ]; then
                    echo "$arch: no index at $url (HTTP 404) - skipping"
                else
                    echo "$arch: fetch failed (curl exit $rc, http $code): $url" >&2
                    had_error=1
                fi
                continue
            fi
            ;;
    esac
    had_index=1

    # Extract the APKINDEX member to stdout; a tarball that cannot be read
    # is a fetch/read error, NOT a missing arch (the workflow must not push
    # the sentinel over a broken index).
    rc=0
    tar -xzOf "$tarball" APKINDEX > "$tmpdir/APKINDEX" 2>/dev/null || rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "$arch: cannot read the index at $url (not a valid APKINDEX.tar.gz?)" >&2
        had_error=1
        continue
    fi

    # Safe when the index ends with a newline: tail emits exactly one byte,
    # and a lone newline reads as an empty line to grep.
    if tail -c 1 "$tmpdir/APKINDEX" | grep -q '^$'; then
        echo "$arch: index ends with a newline - nothing hidden"
        continue
    fi

    # No trailing newline: apk will drop the LAST record. Records are blocks
    # of KEY:value lines separated by empty lines; walk the last block.
    last=$(awk '
        /^$/ { name = ""; version = ""; next }
        { if (substr($0, 1, 2) == "P:") name = substr($0, 3);
          if (substr($0, 1, 2) == "V:") version = substr($0, 3) }
        END { print name " " version }
    ' "$tmpdir/APKINDEX")
    name=${last%% *}
    version=${last#* }

    if [ "$name" = "$SENTINEL_NAME" ]; then
        echo "$arch: sentinel record is last - nothing hidden"
    else
        echo "$arch: last record $name $version is hidden from apk"
        had_hidden=1
    fi
done

# 2 wins over 1: a fetch/read error must fail the publish outright.
if [ "$had_error" -eq 1 ]; then
    exit 2
fi
if [ "$had_hidden" -eq 1 ]; then
    exit 1
fi
if [ "$had_index" -eq 0 ]; then
    echo "$dist: no index on any arch - cannot vouch for this distribution" >&2
    exit 1
fi
exit 0
