#!/bin/sh
# notify-alpine-release.sh - open/close the GitHub "new Alpine release" issue.
#
# Called by discover-alpine.yml with the outputs of discover-alpine.sh:
#   args: <new> <stable> <newest>
#     new    - vX.Y if a new release was detected, else "" (empty)
#     stable - the pinned STABLE base (vX.Y)
#     newest - the newest upstream minor release (vX.Y)
#
# Behavior:
#   - new non-empty: open ONE issue titled "Alpine <new> released - migrate the
#     buildchain" (label alpine-bump), skipping if an open one already covers
#     <new>. Notifies the maintainer in person.
#   - new empty: auto-close any open alpine-bump issues (migration landed).
#
# --dry-run prints the gh write-commands instead of running them, so the script
# can be exercised locally without creating real issues (the read-only
# gh issue list calls still run, to exercise the decision logic).
#
# Requires gh in PATH and GH_TOKEN in env (the workflow passes GITHUB_TOKEN);
# gh infers the repo from the checkout cwd.
set -eu

DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && { DRY_RUN=1; shift; }

NEW="${1:-}"
STABLE="${2:-}"
NEWEST="${3:-}"
PR_URL="${4:-}"    # optional: the draft PR opened by open-alpine-bump-pr.sh
RUN_URL="${5:-}"   # optional: the validation-build run URL
WAITING="${6:-}"   # optional: missing prerequisites (check-alpine-readiness.sh)
LABEL=alpine-bump

# Create-or-update the scoping label (write - guarded by DRY_RUN). gh has no
# --if-not-exists (cli/cli#5450 settled on --force); the old bogus flag made
# this fail silently, then gh issue create 422'd on the missing label. Warn,
# don't fail: if this token cannot manage labels, the issue step below
# surfaces the real error.
if [ "$DRY_RUN" = 1 ]; then
  echo "+ gh label create $LABEL --color BFD4F2 --force"
else
  gh label create "$LABEL" --color BFD4F2 --force 2>/dev/null \
    || echo "WARN: gh label create $LABEL failed (continuing)" >&2
fi

if [ -n "$NEW" ]; then
  # Notify once: if an open issue already covers this version, skip. Match by
  # the deterministic TITLE, not by label: the release-bot App token that runs
  # this step is label-blind (label-filtered lists return empty for it, and
  # label create/add silently fail - run 44410836953 duplicated #59 into #62
  # that way). .[0] // empty: empty array indexes to null, which // drops.
  title="Alpine $NEW released - migrate the buildchain"
  existing=$(gh issue list --state open \
    --json number,title \
    --jq "[.[] | select(.title == \"$title\") | .number] | .[0] // empty" \
    2>/dev/null || true)
  if [ -n "$existing" ]; then
    echo "Open issue #$existing already covers $NEW - not duplicating."
    exit 0
  fi

  body=$(cat <<EOF
A new stable Alpine release **$NEW** is available upstream; this suite pins **$STABLE**.

This issue is a heads-up only - the migration is a human job (the per-line musl/OpenSSL/gcc breakage a new base causes is not known until it builds):

1. **asterisk-alpine** (this repo): in buildchain/alpine-bases.env set STABLE=$NEW and prepend $STABLE to PREVIOUS (the releases already listed stay).
2. Build all lines on $NEW on a branch; fix breakage per the failure frontier.
3. Publish to the new Cloudsmith alpine/$NEW distribution. The consumer (andrius/asterisk) follows automatically via alpine-sync.yml.
4. Merge; drop a release from PREVIOUS once it is past its upstream end of life (https://alpinelinux.org/releases/).

Source: https://dl-cdn.alpinelinux.org/alpine/
Detected by the discover-alpine.yml workflow. This issue auto-closes once STABLE tracks $NEW.
EOF
)
  # Phase 2 links (present only when called from the propose job).
  if [ -n "$PR_URL" ]; then body="${body}

Draft PR (buildchain change): $PR_URL"; fi
  if [ -n "$RUN_URL" ]; then body="${body}

Validation build (modern tier on $NEW): $RUN_URL"; fi
  # Readiness gate note: when a prerequisite is still missing, the linked run
  # shows validate as skipped - say why, so the issue is self-explanatory.
  if [ -n "$WAITING" ]; then body="${body}

Upstream readiness: not actionable yet - waiting on: $WAITING. Validation builds start automatically (daily retries) once these appear; until then the run linked above shows them skipped."; fi
  if [ "$DRY_RUN" = 1 ]; then
    echo "+ gh issue create --title \"$title\" --label $LABEL --body <<'BODY'"
    printf '%s\n' "$body"
    echo "BODY"
    echo "+ gh issue edit <new> --add-label $LABEL (creation silently drops labels without push access)"
  else
    url=$(gh issue create --title "$title" --label "$LABEL" --body "$body")
    echo "$url"
    # GitHub silently drops labels on issue CREATION for actors without push
    # access (the release-bot App): re-apply the label explicitly, then
    # verify it stuck - the auto-close path lists issues BY LABEL and would
    # otherwise never find (nor close) this issue.
    num=${url##*/}
    gh issue edit "$num" --add-label "$LABEL" >/dev/null 2>&1 || true
    labeled=$(gh issue view "$num" --json labels \
      --jq ".labels | map(.name) | index(\"$LABEL\") != null" 2>/dev/null || echo false)
    [ "$labeled" = true ] \
      || echo "WARN: issue #$num is missing the $LABEL label - auto-close will miss it" >&2
  fi
else
  # STABLE tracks the newest release: auto-close any stale migration issues.
  # Match by the deterministic TITLE pattern, with the label as decoration:
  # App-created issues can end up unlabeled (the propose token cannot manage
  # labels), and this job's label-filtered listing would miss them exactly
  # like the dedup above did (#62).
  MIGRATE_TITLE='^Alpine v[0-9.]+ released - migrate the buildchain$'
  count=$(gh issue list --state open --json number,title \
    --jq "[.[] | select(.title | test(\"$MIGRATE_TITLE\")) | .number] | length" \
    2>/dev/null || echo 0)
  if [ "$count" = "0" ]; then
    echo "Nothing new (STABLE=$STABLE = upstream $NEWEST); no open issues to close."
    exit 0
  fi
  for n in $(gh issue list --state open --json number,title \
      --jq "[.[] | select(.title | test(\"$MIGRATE_TITLE\")) | .number] | .[]"); do
    if [ "$DRY_RUN" = 1 ]; then
      echo "+ gh issue close $n --reason completed --comment \"...STABLE=$STABLE / newest=$NEWEST...\""
    else
      gh issue close "$n" --reason completed \
        --comment "Closing automatically: STABLE now tracks $STABLE (newest upstream $NEWEST). Migration complete."
    fi
  done
  echo "Closed $count stale migration issue(s)."
fi
