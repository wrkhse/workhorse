#!/usr/bin/env bash
set -euo pipefail

# Offline named fixtures for decide-runner-loss.jq and retry-runner-loss.sh,
# plus wiring assertions for the watcher workflow. A stub gh serves synthesized
# jobs pages; no network and no real rerun happens.
root=$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
wrapper="$root/.github/scripts/retry-runner-loss.sh"
decider="$root/.github/scripts/decide-runner-loss.jq"
docs="$root/.github/workflows/docs.yml"
watcher="$root/.github/workflows/fixtures-retry.yml"

[ -f "$wrapper" ] || {
  echo 'FAIL: retry-runner-loss.sh is missing' >&2
  exit 1
}
[ -f "$decider" ] || {
  echo 'FAIL: decide-runner-loss.jq is missing' >&2
  exit 1
}
for f in "$docs" "$watcher"; do
  [ -f "$f" ] || {
    printf 'FAIL: %s is missing\n' "$f" >&2
    exit 1
  }
done

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

name='review-fixtures (macos-latest)'
stub="$tmp/gh"
log="$tmp/calls.log"
listlog="$tmp/list.log"
out="$tmp/out"
summary="$tmp/summary"
RC=0
STUB_LIST_RC=0
STUB_RERUN_RC=0

# One job. conclusion and runner_id are JSON literals so a null stays null, as
# the GitHub API sends for a job that never reached a runner.
job() {
  local jname="$1" status="$2" conclusion="$3" runner_id="$4"
  local steps="$5" attempt="$6" id="$7"
  jq -nc \
    --arg name "$jname" \
    --arg status "$status" \
    --argjson conclusion "$conclusion" \
    --argjson runner_id "$runner_id" \
    --argjson steps "$steps" \
    --argjson attempt "$attempt" \
    --argjson id "$id" \
    '{name:$name, id:$id, run_attempt:$attempt, status:$status,
      conclusion:$conclusion, runner_id:$runner_id,
      steps:[range(0;$steps)|{number:.,name:"step"}]}'
}

jobs_page() {
  jq -nc --argjson job "$1" '{total_count:1, jobs:[$job]}'
}

two_jobs_page() {
  jq -nc --argjson first "$1" --argjson second "$2" \
    '{total_count:2, jobs:[$first,$second]}'
}

decide() {
  local conclusion="$1" json="$2"
  printf '%s\n' "$json" | jq -rs --arg run_conclusion "$conclusion" -f "$decider"
}

check_decision() {
  local fixture="$1" conclusion="$2" expected="$3" json="$4" actual
  actual=$(decide "$conclusion" "$json" | jq -r '.decision')
  if [ "$actual" != "$expected" ]; then
    printf 'FAIL %s: expected decision %s, got %s\n%s\n' \
      "$fixture" "$expected" "$actual" "$json" >&2
    exit 1
  fi
  printf 'ok: %s (decision=%s)\n' "$fixture" "$actual"
}

# --- decider cases (no gh, no rerun) ----------------------------------------

check_decision 'attempt 1 runner loss (runner_id 0)' failure retry \
  "$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 1 111)")"
check_decision 'attempt 1 runner loss (runner_id null)' failure retry \
  "$(jobs_page "$(job "$name" completed '"cancelled"' null 0 1 111)")"
check_decision 'attempt 2 runner loss' failure fail \
  "$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 2 111)")"
check_decision 'attempt 2 loss in a cancelled run' cancelled none \
  "$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 2 111)")"
check_decision 'attempt 1 listed before attempt 2' failure fail \
  "$(two_jobs_page \
    "$(job "$name" completed '"cancelled"' 0 0 1 111)" \
    "$(job "$name" completed '"cancelled"' 0 0 2 222)")"
check_decision 'real macOS test failure' failure none \
  "$(jobs_page "$(job "$name" completed '"failure"' 4242 3 1 111)")"
check_decision 'success' failure none \
  "$(jobs_page "$(job "$name" completed '"success"' 4242 5 1 111)")"
check_decision 'cancelled after steps ran' failure none \
  "$(jobs_page "$(job "$name" completed '"cancelled"' 4242 1 1 111)")"
check_decision 'cancelled with a runner, zero steps' failure none \
  "$(jobs_page "$(job "$name" completed '"cancelled"' 4242 0 1 111)")"
check_decision 'job still running' failure none \
  "$(jobs_page "$(job "$name" in_progress null null 0 1 111)")"
check_decision 'superseded run cancellation' cancelled none \
  "$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 1 111)")"
check_decision 'missing required job' failure error \
  "$(jobs_page "$(job static completed '"cancelled"' 0 0 1 999)")"
check_decision 'missing required job in a cancelled run' cancelled error \
  "$(jobs_page "$(job static completed '"cancelled"' 0 0 1 999)")"

# --- watcher wiring ----------------------------------------------------------
# The watcher runs default-branch code, so a wrong workflow name, a missing
# permission or an ineffective start guard would leave every offline check
# green while no retry ever happens.

docs_name=$(awk '/^name: /{print $2; exit}' "$docs")
[ "$docs_name" = Docs ] || {
  printf 'FAIL: the Docs workflow is named %s; workflows: [Docs] would never match\n' \
    "$docs_name" >&2
  exit 1
}

assert_watcher() {
  local pattern="$1" why="$2"
  if ! grep -qF -- "$pattern" "$watcher"; then
    printf 'FAIL: the watcher does not %s\n' "$why" >&2
    exit 1
  fi
}

assert_watcher_pattern() {
  local pattern="$1" why="$2"
  if ! grep -qE -- "$pattern" "$watcher"; then
    printf 'FAIL: the watcher does not %s\n' "$why" >&2
    exit 1
  fi
}

assert_watcher 'workflows: [Docs]' 'name the Docs workflow as its trigger'
assert_watcher 'types: [completed]' 'run only on a completed run'
assert_watcher 'actions: write' 'grant the one write the rerun API needs'
assert_watcher "workflow_run.conclusion == 'failure'" \
  'start only for a failed or re-run run'
assert_watcher 'workflow_run.run_attempt > 1' 'start for a run past its first attempt'
assert_watcher 'head_repository.full_name == github.repository' \
  'skip a run whose head is another repository'
# The guard must be a job property, not a step key: a step-level if: sits eight
# spaces deep and would be silent, while the job property sits at four.
assert_watcher_pattern '^    if: >-$' \
  'carry its start guard as a job property'
assert_watcher_pattern \
  '^      github\.event\.workflow_run\.head_repository\.full_name == github\.repository &&$' \
  'guard on the same-repository head inside that job property'
if grep -qE '^        if:' "$watcher"; then
  echo 'FAIL: the watcher carries a step-level if:, which can never gate the job' >&2
  exit 1
fi
printf 'ok: the watcher names the Docs workflow, bounds its write, and guards its start\n'

# --- stub gh ----------------------------------------------------------------

cat > "$stub" <<'STUB'
#!/usr/bin/env bash
set -u
case "$*" in
  *--paginate*)
    printf '%s\n' "$*" >> "${STUB_LIST_LOG:?}"
    if [ "${STUB_LIST_RC:-0}" -ne 0 ]; then
      echo 'stub: jobs query failed' >&2
      exit 1
    fi
    cat "${STUB_JOBS_JSON:?}"
    ;;
  *"-X POST"*)
    printf '%s\n' "$*" >> "${STUB_CALL_LOG:?}"
    if [ "${STUB_RERUN_RC:-0}" -ne 0 ]; then
      echo 'stub: rerun refused' >&2
      exit 1
    fi
    ;;
  *)
    echo 'unexpected gh call' >&2
    exit 1
    ;;
esac
STUB
chmod +x "$stub"

run_wrapper() {
  local conclusion="$1" jobs="$2"
  printf '%s\n' "$jobs" > "$tmp/jobs.json"
  : > "$log"
  : > "$listlog"
  RC=0
  GH="$stub" \
    REPO="wrkhse/workhorse" \
    RUN_ID="46421892296" \
    RUN_CONCLUSION="$conclusion" \
    STUB_JOBS_JSON="$tmp/jobs.json" \
    STUB_CALL_LOG="$log" \
    STUB_LIST_LOG="$listlog" \
    STUB_LIST_RC="$STUB_LIST_RC" \
    STUB_RERUN_RC="$STUB_RERUN_RC" \
    GITHUB_STEP_SUMMARY="$summary" \
    bash "$wrapper" > "$out" 2>&1 || RC=$?
}

# A) an attempt-2 runner loss in a failed run leaves the required check
# unsatisfied (cancelled), with the infrastructure cause named; nothing is
# retried.
jobs=$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 2 111)")
: > "$summary"
run_wrapper failure "$jobs"
[ "$RC" -eq 1 ] || {
  printf 'FAIL A: expected rc 1, got %s\n' "$RC" >&2
  exit 1
}
[ ! -s "$log" ] || { echo 'FAIL A: a rerun was dispatched' >&2; exit 1; }
grep -qF '::error title=runner_loss_unrecovered::' "$out" || {
  echo 'FAIL A: missing named error' >&2
  exit 1
}
grep -qF 'stays unsatisfied (cancelled)' "$out" || {
  echo 'FAIL A: the required check is not named unsatisfied (cancelled)' >&2
  exit 1
}
grep -qF 'no skip can satisfy the required context' "$summary" || {
  echo 'FAIL A: summary has no infrastructure cause' >&2
  exit 1
}
printf 'ok: attempt-2 runner loss leaves the required check unsatisfied (cancelled)\n'

# B) a real macOS test failure still fails the workflow: no retry, no skip.
jobs=$(jobs_page "$(job "$name" completed '"failure"' 4242 3 1 111)")
printf 'seed\n' > "$summary"
run_wrapper failure "$jobs"
[ "$RC" -eq 0 ] || {
  printf 'FAIL B: expected rc 0, got %s\n' "$RC" >&2
  exit 1
}
[ ! -s "$log" ] || { echo 'FAIL B: a rerun was dispatched' >&2; exit 1; }
grep -qF '::notice title=no_retry_needed::' "$out" || {
  echo 'FAIL B: missing no-retry notice' >&2
  exit 1
}
if grep -qF '::error title=' "$out"; then
  echo 'FAIL B: an error annotation was emitted' >&2
  exit 1
fi
[ "$(cat "$summary")" = seed ] || {
  echo 'FAIL B: step summary changed' >&2
  exit 1
}
printf 'ok: a real macOS test failure is not retried or skipped; the required check stays failing\n'

# C) a verified attempt-1 runner loss dispatches exactly one rerun against the
# latest attempt's jobs.
jobs=$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 1 111)")
: > "$summary"
run_wrapper failure "$jobs"
[ "$RC" -eq 0 ] || {
  printf 'FAIL C: expected rc 0, got %s\n' "$RC" >&2
  exit 1
}
calls=$(grep -c . "$log" || true)
[ "$calls" -eq 1 ] || {
  printf 'FAIL C: call log has %s lines, expected 1\n' "$calls" >&2
  exit 1
}
grep -qF '/actions/jobs/111/rerun' "$log" || {
  echo 'FAIL C: rerun did not target job 111' >&2
  exit 1
}
grep -qF 'jobs?filter=latest' "$listlog" || {
  echo 'FAIL C: the jobs query does not ask for the latest attempt' >&2
  exit 1
}
grep -qF '::notice title=runner_loss_retry::' "$out" || {
  echo 'FAIL C: missing retry notice' >&2
  exit 1
}
grep -qF 'One rerun of job 111 was dispatched' "$summary" || {
  echo 'FAIL C: summary does not record the single rerun' >&2
  exit 1
}
printf 'ok: exactly one rerun is dispatched on attempt 1\n'

# D) an unverified decision (required job missing) is refused.
jobs=$(jobs_page "$(job static completed '"cancelled"' 0 0 1 999)")
: > "$summary"
run_wrapper failure "$jobs"
[ "$RC" -eq 1 ] || {
  printf 'FAIL D: expected rc 1, got %s\n' "$RC" >&2
  exit 1
}
[ ! -s "$log" ] || { echo 'FAIL D: a rerun was dispatched' >&2; exit 1; }
grep -qF '::error title=runner_loss_decision_error::' "$out" || {
  echo 'FAIL D: missing decision error' >&2
  exit 1
}
printf 'ok: an unverified result is refused without a rerun\n'

# E) a superseded run cancellation carries the same empty job signature but is
# not a lost runner, so it is never retried or reported.
jobs=$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 1 111)")
printf 'seed\n' > "$summary"
run_wrapper cancelled "$jobs"
[ "$RC" -eq 0 ] || {
  printf 'FAIL E: expected rc 0, got %s\n' "$RC" >&2
  exit 1
}
[ ! -s "$log" ] || { echo 'FAIL E: a rerun was dispatched' >&2; exit 1; }
grep -qF '::notice title=no_retry_needed::' "$out" || {
  echo 'FAIL E: missing no-retry notice' >&2
  exit 1
}
[ "$(cat "$summary")" = seed ] || {
  echo 'FAIL E: step summary changed' >&2
  exit 1
}
printf 'ok: a superseded run cancellation is not retried\n'

# F) a refused rerun fails loudly instead of passing silently.
jobs=$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 1 111)")
: > "$summary"
STUB_RERUN_RC=1
run_wrapper failure "$jobs"
STUB_RERUN_RC=0
[ "$RC" -eq 1 ] || {
  printf 'FAIL F: expected rc 1, got %s\n' "$RC" >&2
  exit 1
}
calls=$(grep -c . "$log" || true)
[ "$calls" -eq 1 ] || {
  printf 'FAIL F: call log has %s lines, expected 1\n' "$calls" >&2
  exit 1
}
grep -qF '::error title=runner_loss_retry_failed::' "$out" || {
  echo 'FAIL F: missing retry-failed error' >&2
  exit 1
}
if grep -qF '::notice title=runner_loss_retry::' "$out"; then
  echo 'FAIL F: a retry notice was printed for a refused rerun' >&2
  exit 1
fi
printf 'ok: a refused rerun fails by name and is not counted as retried\n'

# G) an unreadable jobs list fails loudly without a rerun.
jobs=$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 1 111)")
: > "$summary"
STUB_LIST_RC=1
run_wrapper failure "$jobs"
STUB_LIST_RC=0
[ "$RC" -eq 1 ] || {
  printf 'FAIL G: expected rc 1, got %s\n' "$RC" >&2
  exit 1
}
[ ! -s "$log" ] || { echo 'FAIL G: a rerun was dispatched' >&2; exit 1; }
grep -qF '::error title=runner_loss_query_failed::' "$out" || {
  echo 'FAIL G: missing query-failed error' >&2
  exit 1
}
printf 'ok: an unreadable jobs list fails by name without a rerun\n'

# H) the retry path cannot turn a real macOS failure green: attempt 1 is a
# runner loss and dispatches one rerun, the rerun reports a real test failure,
# and that failure is left blocking with no second rerun and no error line.
jobs=$(jobs_page "$(job "$name" completed '"cancelled"' 0 0 1 111)")
: > "$summary"
run_wrapper failure "$jobs"
[ "$RC" -eq 0 ] || {
  printf 'FAIL H: expected rc 0 for the runner loss, got %s\n' "$RC" >&2
  exit 1
}
calls=$(grep -c . "$log" || true)
[ "$calls" -eq 1 ] || {
  printf 'FAIL H: the runner loss made %s rerun calls, expected 1\n' "$calls" >&2
  exit 1
}
jobs=$(jobs_page "$(job "$name" completed '"failure"' 4242 3 2 111)")
run_wrapper failure "$jobs"
[ "$RC" -eq 0 ] || {
  printf 'FAIL H: expected rc 0 for the real failure, got %s\n' "$RC" >&2
  exit 1
}
[ ! -s "$log" ] || {
  echo 'FAIL H: a real macOS failure was rerun' >&2
  exit 1
}
if grep -qF '::error title=' "$out"; then
  echo 'FAIL H: an error annotation was emitted for a real macOS failure' >&2
  exit 1
fi
grep -qF 'job produced a real result (failure), no retry' "$out" || {
  echo 'FAIL H: the real failure was not named a real result' >&2
  exit 1
}
printf 'ok: a rerun that reports a real macOS failure stays failing and is never rerun\n'

printf 'ok: all runner-loss retry fixtures passed\n'
