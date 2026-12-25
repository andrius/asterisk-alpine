#!/bin/sh
# Test that every scheduled workflow reports its own failure.
#
# build-edge failed on 2026-12-14 and nobody noticed for a week, so each
# workflow with a schedule must have a notify-failure job that
#   - waits for every other job of the workflow (a job left out of `needs`
#     could fail without a message),
#   - runs on failure() and never for a pull request,
#   - calls _notify-failure.yml with the secrets.
#
# Run: sh scripts/test-notify-failure.sh   (exit 0 = all cases pass)
set -u

cd "$(dirname "$0")/../.github/workflows" || exit 1
fail=0
bad() { echo "FAIL $1"; fail=1; }

shared=_notify-failure.yml
if [ -f "$shared" ]; then
    # The chat is a setting of its own: vars.TELEGRAM_CHAT_ID is the public
    # release channel and must not receive build failures.
    for want in 'workflow_call' 'andrius/asterisk/.github/actions/telegram-notify@' \
        'secrets.TELEGRAM_BOT_TOKEN' 'secrets.TELEGRAM_ALERT_CHAT_ID'; do
        grep -q "$want" "$shared" || bad "$shared: no $want"
    done
    grep -v '^ *#' "$shared" | grep -q 'vars.TELEGRAM_CHAT_ID' && bad "$shared: posts to the public release channel"
else
    bad "$shared: missing"
fi

count=0
for f in $(grep -l '^  schedule:' ./*.yml); do
    count=$((count + 1))
    f=${f#./}
    job=$(awk '/^jobs:/{j=1} j&&/^  notify-failure:/{p=1;next} p&&/^  [A-Za-z0-9_-]+:/{exit} p' "$f")
    [ -n "$job" ] || { bad "$f: no notify-failure job"; continue; }
    needs=$(echo "$job" | sed -n 's/^    needs: *\[\(.*\)\]$/ \1 /p' | tr ',' ' ')
    for other in $(awk '/^jobs:/{j=1;next} j&&/^  [A-Za-z0-9_-]+:/{sub(/:.*/,"");gsub(/ /,"");print}' "$f"); do
        [ "$other" = notify-failure ] && continue
        case "$needs" in *" $other "*) ;; *) bad "$f: notify-failure does not wait for $other" ;; esac
    done
    echo "$job" | grep -q '^    if: .*failure()' || bad "$f: notify-failure does not run on failure()"
    if grep -q '^  pull_request:' "$f"; then
        echo "$job" | grep -q "^    if: .*github.event_name != 'pull_request'" || bad "$f: notify-failure also runs for pull requests"
    fi
    echo "$job" | grep -q "^    uses: ./.github/workflows/$shared\$" || bad "$f: notify-failure does not call $shared"
    echo "$job" | grep -q '^    secrets: inherit$' || bad "$f: notify-failure does not pass the secrets"
done
# allow_fail keeps a run green, so failure() never fires for that leg.
grep -q '^      allow_fail: true' build-edge.yml && bad "build-edge.yml: hides the failure of a released Asterisk line"
[ "$count" -ge 5 ] || bad "only $count scheduled workflows found, expected at least 5"

[ "$fail" -eq 0 ] && echo "ok   $count scheduled workflows report their failures"
exit "$fail"
