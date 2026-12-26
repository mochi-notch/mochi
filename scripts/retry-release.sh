#!/bin/bash
# Starts a release again when GitHub gave up on it before a Mac was free.
# Leaves alone releases that really failed, that someone cancelled, or that a newer version replaced.
# Usage: retry-release.sh <run id> <tag>
set -euo pipefail

run="${1:?run id}"
tag="${2:?tag}"
repo="repos/${GITHUB_REPOSITORY:?}"
max_attempts=6 # the first try plus five more
pause="${RETRY_PAUSE:-300}"
poll="${RETRY_POLL:-60}"

[[ "$run" =~ ^[0-9]+$ && "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Not a release: $run $tag"; exit 0; }

# True when the only thing that went wrong is that jobs were dropped while waiting for a machine.
never_started() {
  local jobs id conclusion runner messages dropped=0
  jobs="$(gh api "$repo/actions/runs/$run/attempts/$1/jobs" --jq '.jobs[] | "\(.id) \(.conclusion) \(.runner_id // 0)"')"
  [[ -n "$jobs" ]] || return 1
  while read -r id conclusion runner; do
    [[ "$conclusion" == success || "$conclusion" == skipped ]] && continue
    [[ "$conclusion" == cancelled && "$runner" == 0 ]] || return 1
    messages="$(gh api "$repo/check-runs/$id/annotations" --jq '.[].message')"
    [[ "$messages" == *"not acquired by Runner"* ]] || return 1
    dropped=1
  done <<< "$jobs"
  ((dropped))
}

newest_tag() {
  gh api --paginate "$repo/tags?per_page=100" --jq '.[].name' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1
}

while true; do
  read -r status conclusion attempt <<< "$(gh api "$repo/actions/runs/$run" --jq '"\(.status) \(.conclusion) \(.run_attempt)"')"
  if [[ "$status" != completed ]]; then
    sleep "$poll"
    continue
  fi
  [[ "$conclusion" == failure ]] || { echo "$tag ended with: $conclusion."; exit 0; }
  never_started "$attempt" || { echo "$tag failed for a real reason, so it needs a person."; exit 0; }
  ((attempt < max_attempts)) || { echo "$tag found no free Mac in $attempt tries. Start it again by hand." >&2; exit 1; }

  sleep "$pause"
  newest="$(newest_tag)"
  [[ "$newest" == "$tag" ]] || { echo "$newest is newer than $tag, so $tag stays unpublished."; exit 0; }
  # Someone may have started it again by hand during the pause.
  [[ "$(gh api "$repo/actions/runs/$run" --jq '"\(.status) \(.run_attempt)"')" == "completed $attempt" ]] || continue
  echo "No Mac was free for $tag. Starting try $((attempt + 1)) of $max_attempts."
  # Keeps what already passed, so a finished build or test isn't done twice.
  gh api --method POST "$repo/actions/runs/$run/rerun-failed-jobs" >/dev/null
  sleep "$poll"
done
