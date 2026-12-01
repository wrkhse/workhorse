#!/bin/sh
# Prove the container's own limits before running the command: kiri only
# warns when a cgroup controller file is missing, so fail closed here.
set -eu

fail() {
    echo "wrkhse-preflight: sandbox not enforced: $1 (want $2, got $3)" >&2
    exit 70
}

read_file() {
    cat "$1" 2>/dev/null || echo unreadable
}

expect_file() {
    got=$(read_file "$1")
    [ "$got" = "$2" ] || fail "$1" "$2" "$got"
}

expect_file /sys/fs/cgroup/memory.max "$WRKHSE_EXPECT_MEMORY"
expect_file /sys/fs/cgroup/pids.max "$WRKHSE_EXPECT_PIDS"

cpu=$(read_file /sys/fs/cgroup/cpu.max)
want_cpu="$WRKHSE_EXPECT_CPU_QUOTA 100000"
[ "$cpu" = "$want_cpu" ] || fail /sys/fs/cgroup/cpu.max "$want_cpu" "$cpu"

for cap in CapBnd CapEff; do
    got=$(awk -v k="$cap:" '$1 == k { print $2 }' /proc/self/status \
        2>/dev/null || true)
    [ "$got" = 0000000000000000 ] \
        || fail "$cap" 0000000000000000 "${got:-unreadable}"
done

got=$(awk '$1 == "NoNewPrivs:" { print $2 }' /proc/self/status \
    2>/dev/null || true)
[ "$got" = 1 ] || fail NoNewPrivs 1 "${got:-unreadable}"

if [ "$WRKHSE_EXPECT_NETWORK" = none ]; then
    got=$(awk -F: 'NR > 2 { gsub(/ /, "", $1); printf "%s ", $1 }' \
        /proc/net/dev 2>/dev/null || echo unreadable)
    [ "$got" = "lo " ] || fail "network interfaces" lo "$got"
fi

exec "$@"
