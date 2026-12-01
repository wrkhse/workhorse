#!/usr/bin/env bash
# CI only: this test builds the image, starts containers, removes docker
# volumes and holds the queue locks. Never run it on a workstation.
set -euo pipefail
if [[ -z "${CI:-}" ]]; then
  echo 'wrkhse-check e2e runs only in CI' >&2
  exit 0
fi

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DIR="$ROOT/tools/wrkhse-check"
CLI="$DIR/wrkhse-check"
FIXTURE="$DIR/fixture"
export WRKHSE_CHECK_CONTEXT=default
export WRKHSE_CHECK_CPUS=4

work="$(mktemp -d)"
holder_pid=""

cleanup() {
  if [[ -n "$holder_pid" ]]; then
    kill "$holder_pid" 2> /dev/null || true
    wait "$holder_pid" 2> /dev/null || true
  fi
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

python3 -u - > "$work/holder.out" << 'EOF' &
import fcntl, os, time

state = os.path.expanduser("~/.local/state/wrkhse-check")
os.makedirs(state, mode=0o700, exist_ok=True)
locks = []
for slot in ("slot-0.lock", "slot-1.lock"):
    handle = open(os.path.join(state, slot), "a")
    fcntl.flock(handle, fcntl.LOCK_EX)
    locks.append(handle)
print("held", flush=True)
time.sleep(300)
EOF
holder_pid=$!

held=0
for _ in $(seq 1 30); do
  if grep -qx held "$work/holder.out"; then
    held=1
    break
  fi
  sleep 1
done
[[ "$held" -eq 1 ]] || fail 'lock holder did not take both slots in 30s'

expect_exit 75 'queue timeout' -- \
  env WRKHSE_CHECK_QUEUE_TIMEOUT=3 python3 "$CLI" "$FIXTURE" fmt
expect_stderr 'queue timeout' 'queue timeout'

kill "$holder_pid"
wait "$holder_pid" 2> /dev/null || true
holder_pid=""

leftovers="$(docker ps -a --filter label=wrkhse-check=1 -q)"
[[ -z "$leftovers" ]] || fail "containers left behind: $leftovers"

echo 'wrkhse-check e2e: all checks passed'
