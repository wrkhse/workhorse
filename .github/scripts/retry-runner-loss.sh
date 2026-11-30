#!/usr/bin/env bash
set -euo pipefail

# Bounded runner-loss retry for the single REQUIRED macOS fixtures check.
#
# Only a VERIFIED zero-step, runner-less cancellation of a failed run on
# run_attempt == 1 is retried, once, on a fresh runner. Attempt >= 2 and every
# real result are left alone: the required check stays unsatisfied and the
# infrastructure cause is named. This script NEVER emits a skip: no skip can
# satisfy the required context "review-fixtures (macos-latest)".

: "${REPO:?REPO is required}"
: "${RUN_ID:?RUN_ID is required}"
: "${RUN_CONCLUSION:?RUN_CONCLUSION is required}"
GH="${GH:-gh}"

root=$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
program="$root/.github/scripts/decide-runner-loss.jq"

# filter=latest is the API default and names the intent: only the current
# attempt's jobs are read, so a spent retry shows up as run_attempt 2.
if ! pages=$("$GH" api --paginate \
  "repos/$REPO/actions/runs/$RUN_ID/jobs?filter=latest"); then
  printf '::error title=runner_loss_query_failed::could not read the jobs of run %s; the required check cannot be assessed\n' \
    "$RUN_ID"
  exit 1
fi

if ! decision=$(printf '%s\n' "$pages" \
  | jq -rs --arg run_conclusion "$RUN_CONCLUSION" -f "$program"); then
  printf '::error title=runner_loss_decision_error::the runner-loss decision failed for run %s; refusing to retry\n' \
    "$RUN_ID"
  exit 1
fi

d=$(printf '%s\n' "$decision" | jq -r '.decision // empty')
job_id=$(printf '%s\n' "$decision" | jq -r '.job_id // empty')
attempt=$(printf '%s\n' "$decision" | jq -r '.attempt // empty')
why=$(printf '%s\n' "$decision" | jq -r '.why // empty')

case "$d" in
  retry)
    if ! "$GH" api -X POST "repos/$REPO/actions/jobs/$job_id/rerun" > /dev/null; then
      printf '::error title=runner_loss_retry_failed::%s; the one rerun of job %s was refused. Required review-fixtures (macos-latest) stays unsatisfied; no skip was emitted.\n' \
        "$why" "$job_id"
      exit 1
    fi
    printf '::notice title=runner_loss_retry::%s; rerunning job %s once on a fresh runner\n' \
      "$why" "$job_id"
    {
      printf '%s\n' "Runner loss: $why."
      printf '%s\n' "One rerun of job $job_id was dispatched on a fresh runner; no further retry follows."
    } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
    ;;
  fail)
    printf '::error title=runner_loss_unrecovered::%s; job %s attempt %s. Required review-fixtures (macos-latest) stays unsatisfied (cancelled); no skip was emitted and no further retry is made.\n' \
      "$why" "$job_id" "$attempt"
    {
      printf '%s\n' 'Infrastructure cause: the required check review-fixtures (macos-latest) could not start on a fresh runner.'
      printf '%s\n' 'The required check stays unsatisfied (cancelled); no skip can satisfy the required context, and no further retry is made.'
    } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
    exit 1
    ;;
  none)
    printf '::notice title=no_retry_needed::%s; the required check result stands\n' "$why"
    exit 0
    ;;
  *)
    printf '::error title=runner_loss_decision_error::%s; refusing to retry an unverified result\n' "$why"
    exit 1
    ;;
esac
