#!/bin/bash
# Starts a release or test run again when GitHub gave up on it before a Mac was free.
# Leaves alone runs that really failed, that someone cancelled, or that newer code replaced.
# Usage: retry-run.sh <run id>
set -euo pipefail

run="${1:?run id}"
repo="repos/${GITHUB_REPOSITORY:?}"
max_attempts=6 # the first try plus five more
pause="${RETRY_PAUSE:-300}"
poll="${RETRY_POLL:-60}"

[[ "$run" =~ ^[0-9]+$ ]] || { echo "Not a run: $run" >&2; exit 2; }

# Asks GitHub, trying again for a while. Stops with an error instead of guessing when GitHub can't answer.
ask() {
  local try
  for try in 1 2 3 4 5; do
    gh api "$@" && return
    ((try == 5)) || sleep "$poll"
  done
  echo "GitHub didn't answer: $1" >&2
  return 1
}

about="$(ask "$repo/actions/runs/$run" --jq '[.name, .head_branch, .head_sha] | @tsv')" || exit 1
IFS=$'\t' read -r workflow ref commit <<< "$about"
if [[ "$workflow" == Release && ! "$ref" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Not a release tag: $ref"
  exit 0
fi

# True when the only thing that went wrong is that jobs were dropped while waiting for a machine.
never_started() {
  local jobs id conclusion runner messages dropped=0
  jobs="$(ask "$repo/actions/runs/$run/attempts/$1/jobs" --jq '.jobs[] | "\(.id) \(.conclusion) \(.runner_id // 0)"')" || exit 1
  [[ -n "$jobs" ]] || return 1
  while read -r id conclusion runner; do
    [[ "$conclusion" == success || "$conclusion" == skipped ]] && continue
    [[ "$conclusion" == cancelled && "$runner" == 0 ]] || return 1
    messages="$(ask "$repo/check-runs/$id/annotations" --jq '.[].message')" || exit 1
    [[ "$messages" == *"not acquired by Runner"* ]] || return 1
    dropped=1
  done <<< "$jobs"
  ((dropped))
}

# A release is replaced by a newer tag, and a test run by a newer commit on its branch.
still_current() {
  local tags heads
  if [[ "$workflow" == Release ]]; then
    tags="$(ask "$repo/tags?per_page=100" --paginate --jq '.[].name')" || exit 1
    [[ "$(grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' <<< "$tags" | sort -V | tail -n 1)" == "$ref" ]]
  else
    # Matches every branch that starts with this name, so pick out the exact one.
    heads="$(ask "$repo/git/matching-refs/heads/$ref" --jq '.[] | "\(.ref) \(.object.sha)"')" || exit 1
    grep -qxF "refs/heads/$ref $commit" <<< "$heads"
  fi
}

while true; do
  now="$(ask "$repo/actions/runs/$run" --jq '"\(.status) \(.conclusion) \(.run_attempt)"')" || exit 1
  read -r status conclusion attempt <<< "$now"
  if [[ "$status" != completed ]]; then
    sleep "$poll"
    continue
  fi
  [[ "$conclusion" == failure ]] || { echo "$workflow for $ref ended with: $conclusion."; exit 0; }
  never_started "$attempt" || { echo "$workflow for $ref failed for a real reason, so it needs a person."; exit 0; }
  ((attempt < max_attempts)) || { echo "$workflow for $ref found no free Mac in $attempt tries. Start it again by hand." >&2; exit 1; }

  sleep "$pause"
  still_current || { echo "Something newer replaced $ref at $commit, so this stays as it is."; exit 0; }
  # Someone may have started it again by hand during the pause.
  now="$(ask "$repo/actions/runs/$run" --jq '"\(.status) \(.run_attempt)"')" || exit 1
  [[ "$now" == "completed $attempt" ]] || continue
  echo "No Mac was free. Starting try $((attempt + 1)) of $max_attempts."
  # Keeps what already passed, so a finished build or test isn't done twice.
  gh api --method POST "$repo/actions/runs/$run/rerun-failed-jobs" >/dev/null
  sleep "$poll"
done
