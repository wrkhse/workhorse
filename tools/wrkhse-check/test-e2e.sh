#!/usr/bin/env bash
# CI only: this test builds the image, starts containers, removes docker
# volumes and holds the queue locks. Never run it on a workstation.
#
# Not exercised: exit 70 (preflight finds a limit unenforced) and exit 137
# (SIGKILL after OOM). Forcing an unenforced limit or an 8 GB allocation on a
# hosted runner is impractical.
set -euo pipefail
if [[ -z "${CI:-}" ]]; then
  echo 'wrkhse-check e2e runs only in CI' >&2
  exit 0
fi

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DIR="$ROOT/tools/wrkhse-check"
CLI="$DIR/wrkhse-check"
FIXTURE="$DIR/fixture"
SLOW="$DIR/fixture-slow"
export WRKHSE_CHECK_CONTEXT=default
export WRKHSE_CHECK_CPUS=4

work="$(mktemp -d)"
holder_pid=""
bg_pid=""
name=""

cleanup() {
  local pid
  for pid in "$holder_pid" "$bg_pid"; do
    if [[ -n "$pid" ]]; then
      kill "$pid" 2> /dev/null || true
      wait "$pid" 2> /dev/null || true
    fi
  done
  rm -rf "$work"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# expect_exit <code> <label> -- <cmd...>: run cmd, require the exact exit code.
expect_exit() {
  local want="$1" label="$2"
  shift 2
  [[ "$1" == "--" ]] || fail "expect_exit $label: missing --"
  shift

  local got=0
  "$@" 2> "$work/stderr" || got=$?
  cat "$work/stderr" >&2

  if [[ "$got" -ne "$want" ]]; then
    fail "$label: exit $got, expected $want"
  fi

  echo "ok: $label (exit $got)"
}

# expect_stderr <text> <label>: the last expect_exit's stderr holds text.
expect_stderr() {
  grep -qF -- "$1" "$work/stderr" || fail "$2: stderr lacks '$1'"
}

# start_holder <lock...>: hold LOCK_EX on each named lock in the state dir,
# in the background, until stop_holder. Sets holder_pid.
start_holder() {
  rm -f "$work/holder.out"
  python3 -u - "$@" > "$work/holder.out" << 'EOF' &
import fcntl, os, sys, time

state = os.path.expanduser("~/.local/state/wrkhse-check")
os.makedirs(state, mode=0o700, exist_ok=True)
locks = []
for lock in sys.argv[1:]:
    handle = open(os.path.join(state, lock), "a")
    fcntl.flock(handle, fcntl.LOCK_EX)
    locks.append(handle)
print("held", flush=True)
time.sleep(300)
EOF
  holder_pid=$!

  local _
  for _ in $(seq 1 30); do
    if grep -qx held "$work/holder.out" 2> /dev/null; then
      return 0
    fi
    sleep 1
  done
  fail "lock holder did not take $* in 30s"
}

stop_holder() {
  kill "$holder_pid"
  wait "$holder_pid" 2> /dev/null || true
  holder_pid=""
}

# start_bg <label> <cmd...>: run cmd in the background, stdout and stderr to
# $work/<label>.log. SIGINT is reset to default: bash ignores it in background
# jobs. Sets bg_pid.
start_bg() {
  local label="$1"
  shift
  env --default-signal=INT "$@" > "$work/$label.log" 2>&1 &
  bg_pid=$!
}

# wait_running <log>: wait for the run's container to be running its test.
# Sets name.
wait_running() {
  local log="$1" _ state
  name=""

  for _ in $(seq 1 120); do
    name="$(sed -n 's/.*(\(wrkhse-check-[0-9a-f]\{16\}\)).*/\1/p' "$log" \
      | head -1)"

    if [[ -n "$name" ]]; then
      state="$(docker container inspect -f '{{.State.Status}}' "$name" \
        2> /dev/null || true)"

      if [[ "$state" == running ]] \
        && grep -qE 'test sleeps|running 1 test' "$log"; then
        return 0
      fi
    fi

    sleep 1
  done

  cat "$log" >&2
  fail "no running test container in $log after 120s (name '$name')"
}

# expect_bg_exit <code> <label>: the background run exits with exactly code.
expect_bg_exit() {
  local want="$1" label="$2" got=0
  wait "$bg_pid" || got=$?
  bg_pid=""
  cat "$work/$label.log" >&2

  if [[ "$got" -ne "$want" ]]; then
    fail "$label: exit $got, expected $want"
  fi

  echo "ok: $label (exit $got)"
}

# expect_log <label> <text>: the background run's log holds text.
expect_log() {
  grep -qF -- "$2" "$work/$1.log" || fail "$1: log lacks '$2'"
}

# expect_container_gone <label>: the run's container was removed.
expect_container_gone() {
  if docker container inspect "$name" > /dev/null 2>&1; then
    fail "$1: container $name still exists"
  fi
}

# Usage and env refusals come before the image check, so need no image.
expect_exit 2 'usage: no args' -- python3 "$CLI"
expect_exit 2 'usage: unknown kind' -- python3 "$CLI" "$FIXTURE" mutants
expect_exit 2 'usage: extra arg' -- python3 "$CLI" "$FIXTURE" check extra
expect_exit 2 'usage: cpus 7' -- \
  env WRKHSE_CHECK_CPUS=7 python3 "$CLI" "$FIXTURE" fmt
expect_exit 2 'usage: bad context' -- \
  env WRKHSE_CHECK_CONTEXT=other python3 "$CLI" "$FIXTURE" fmt
expect_exit 2 'usage: default context outside CI' -- \
  env -u CI WRKHSE_CHECK_CONTEXT=default python3 "$CLI" "$FIXTURE" fmt
expect_stderr 'accepted only in CI' 'usage: default context outside CI'
expect_exit 2 'usage: cpus four digits' -- \
  env WRKHSE_CHECK_CPUS=0007 python3 "$CLI" "$FIXTURE" fmt
expect_stderr 'WRKHSE_CHECK_CPUS' 'usage: cpus four digits'
huge="$(printf '9%.0s' {1..5000})"
expect_exit 2 'usage: cpus 5000 digits' -- \
  env WRKHSE_CHECK_CPUS="$huge" python3 "$CLI" "$FIXTURE" fmt
expect_exit 2 'usage: cpus arabic-indic digit' -- \
  env WRKHSE_CHECK_CPUS='٣' python3 "$CLI" "$FIXTURE" fmt
expect_exit 2 'usage: queue timeout 901' -- \
  env WRKHSE_CHECK_QUEUE_TIMEOUT=901 python3 "$CLI" "$FIXTURE" fmt
expect_exit 2 'usage: run timeout outside CI' -- \
  env -u CI WRKHSE_CHECK_RUN_TIMEOUT=5 python3 "$CLI" "$FIXTURE" fmt
expect_stderr 'accepted only in CI' 'usage: run timeout outside CI'

# CI stays set here: the image checks run with context default.
recipe="$(cat "$DIR/Dockerfile" "$DIR/preflight.sh" | sha256sum | cut -d' ' -f1)"

docker build -t wrkhse-check:rust "$DIR"
expect_exit 78 'stale image refused' -- python3 "$CLI" "$FIXTURE" fmt
expect_stderr 'is stale' 'stale image refused'

docker image rm wrkhse-check:rust
expect_exit 78 'missing image refused' -- python3 "$CLI" "$FIXTURE" fmt
expect_stderr 'is missing' 'missing image refused'

docker build --build-arg WRKHSE_CHECK_RECIPE="$recipe" \
  -t wrkhse-check:rust "$DIR"

docker volume rm -f wrkhse-check-cargo-registry wrkhse-check-cargo-git

expect_exit 78 'offline check before fetch refused' -- \
  python3 "$CLI" "$FIXTURE" check
expect_stderr 'crate cache is empty' 'offline check before fetch refused'

# fetch also proves the fixture's dead-proxy .cargo/config.toml is ignored.
expect_exit 0 'fetch' -- python3 "$CLI" "$FIXTURE" fetch

# test also proves the shared caches are mounted read-only.
for kind in fmt check clippy test; do
  expect_exit 0 "$kind" -- python3 "$CLI" "$FIXTURE" "$kind"
done

start_holder slot-0.lock slot-1.lock
expect_exit 75 'queue timeout' -- \
  env WRKHSE_CHECK_QUEUE_TIMEOUT=3 python3 "$CLI" "$FIXTURE" fmt
expect_stderr 'queue timeout' 'queue timeout'
stop_holder

start_holder cache.lock
expect_exit 75 'cache busy' -- \
  env WRKHSE_CHECK_QUEUE_TIMEOUT=3 python3 "$CLI" "$FIXTURE" fmt
expect_stderr 'crate cache busy' 'cache busy'
stop_holder

# 20 s leaves room to compile the slow fixture before its test sleeps.
expect_exit 124 'run timeout' -- \
  env WRKHSE_CHECK_RUN_TIMEOUT=20 python3 "$CLI" "$SLOW" test
expect_stderr 'limit inside the container' 'run timeout'

start_bg sigint python3 "$CLI" "$SLOW" test
wait_running "$work/sigint.log"
kill -INT "$bg_pid"
expect_bg_exit 130 sigint
expect_log sigint 'interrupted by signal 2'
expect_log sigint 'local result is advisory'
expect_container_gone sigint

# Kill only this run's attach client; the container keeps running.
start_bg attach python3 "$CLI" "$SLOW" test
wait_running "$work/attach.log"
pkill -KILL -f -- "container start --attach $name"
expect_bg_exit 1 attach
expect_log attach 'attach client exited while container'
expect_container_gone attach

leftovers="$(docker ps -a --filter label=wrkhse-check=1 -q)"
[[ -z "$leftovers" ]] || fail "containers left behind: $leftovers"

echo 'wrkhse-check e2e: all checks passed'
