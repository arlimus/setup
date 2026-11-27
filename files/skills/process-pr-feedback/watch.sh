#!/usr/bin/env bash
# Block until a GitHub PR has something new to act on, then print why and exit.
# Meant to run in the background between rounds of the process-pr-feedback skill.
#
# Usage: watch.sh PR_NUMBER [MAX_MINUTES]
#   Polls every $WATCH_INTERVAL seconds (default 60). Exits when, compared to
#   the state at start:
#     - a check failed or was cancelled, or every check finished
#     - a review, review comment, or conversation comment was added
#     - a review thread was resolved or unresolved
#     - the PR's head commit moved (someone pushed)
#     - the PR was merged or closed
#   or after MAX_MINUTES (default 60) with nothing new. The first line of
#   output names the reason: CHANGED, CLOSED, or IDLE.
#   Checks that go from pending to pass don't wake it until all are done.
set -euo pipefail

PR="${1:-}"
MAX_MINUTES="${2:-60}"
INTERVAL="${WATCH_INTERVAL:-60}"

die() { echo "ERROR: $*" >&2; exit 1; }

[[ "$PR" =~ ^[0-9]+$ ]] || die "usage: watch.sh PR_NUMBER [MAX_MINUTES]"
[[ "$MAX_MINUTES" =~ ^[0-9]+$ ]] || die "MAX_MINUTES must be a number."
command -v gh >/dev/null 2>&1 || die "gh (GitHub CLI) is not installed."
REPO="$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null)" \
  || die "not inside a GitHub repository (or gh is not authenticated)."
OWNER="${REPO%%/*}"
NAME="${REPO##*/}"

# snapshot prints one line per fact worth waking for. Two snapshots differ
# exactly when there is something new to look at. Any failed API call fails it
# (callers run it under `||`, where set -e doesn't apply), so a partial
# snapshot never looks like a change.
snapshot() {
  local pr checks
  pr="$(gh pr view "$PR" --repo "$REPO" --json state,headRefOid --jq '"state \(.state)\nhead \(.headRefOid)"')" || return 1
  printf '%s\n' "$pr"
  # failing/cancelled checks by name; pending->pass only matters once all are done
  checks="$(gh pr checks "$PR" --repo "$REPO" --json bucket,workflow,name 2>/dev/null || true)"
  if [[ -z "$checks" || "$checks" == "[]" ]]; then
    # right after a push, checks show up a little later: don't wake for that
    echo "checks pending"
  else
    jq -r '.[] | select(.bucket=="fail" or .bucket=="cancel") | "check \(.bucket) \(.workflow) / \(.name)"' <<< "$checks" | sort
    jq -r 'if any(.[]; .bucket=="pending") then "checks pending" else "checks done" end' <<< "$checks"
  fi
  gh api "repos/$REPO/pulls/$PR/reviews" --paginate --jq '.[] | select(.state!="PENDING") | "review \(.id)"' || return 1
  gh api "repos/$REPO/pulls/$PR/comments" --paginate --jq '.[] | "review-comment \(.id)"' || return 1
  gh api "repos/$REPO/issues/$PR/comments" --paginate --jq '.[] | "comment \(.id)"' || return 1
  gh api graphql \
    -f query='query($owner:String!,$repo:String!,$pr:Int!){repository(owner:$owner,name:$repo){pullRequest(number:$pr){reviewThreads(first:100){nodes{id isResolved}}}}}' \
    -f owner="$OWNER" -f repo="$NAME" -F pr="$PR" \
    --jq '.data.repository.pullRequest.reviewThreads.nodes[] | "thread \(.id) resolved=\(.isResolved)"' || return 1
}

start="$(snapshot)" || die "could not read PR #$PR."
grep -qx 'state OPEN' <<< "$start" || { echo "CLOSED"; grep '^state ' <<< "$start"; exit 0; }

deadline=$(( $(date +%s) + MAX_MINUTES * 60 ))
while (( $(date +%s) < deadline )); do
  sleep "$INTERVAL"
  # transient API errors: try again next round rather than waking for nothing
  now="$(snapshot 2>/dev/null)" || continue
  [[ "$now" == "$start" ]] && continue
  if ! grep -qx 'state OPEN' <<< "$now"; then
    echo "CLOSED"; grep '^state ' <<< "$now"; exit 0
  fi
  echo "CHANGED"
  diff <(printf '%s\n' "$start") <(printf '%s\n' "$now") | grep '^[<>]' | sed 's/^</  gone:/; s/^>/  new: /' || true
  exit 0
done
echo "IDLE"
echo "nothing new on PR #$PR for $MAX_MINUTES minute(s)."
