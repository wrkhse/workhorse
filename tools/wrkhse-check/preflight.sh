#!/bin/sh
# Prove the container's own limits before running the command: kiri only
# warns when a cgroup controller file is missing, so fail closed here.
# Proved: memory, pids and cpu limits; no swap; the uid; no capabilities;
# no-new-privileges; /work mounted read-only; /tmp a tmpfs of the expected
# size; and, for offline kinds, loopback as the only network interface.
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

mount_field() {
    # The last line for a mount point wins: it is the mount on top.
    awk -v m="$1" -v f="$2" '$2 == m { v = $f } END { print v }' \
        /proc/self/mounts 2>/dev/null || true
}

got=$(id -u 2>/dev/null || echo unreadable)
[ "$got" = "$WRKHSE_EXPECT_UID" ] || fail uid "$WRKHSE_EXPECT_UID" "$got"

if [ -e /sys/fs/cgroup/memory.swap.max ]; then
    expect_file /sys/fs/cgroup/memory.swap.max 0
else
    got=$(awk 'END { print NR - 1 }' /proc/swaps 2>/dev/null) \
        || got=unreadable
    [ "$got" = 0 ] || fail swap "no swap device" "$got"
fi

got=$(mount_field /work 4)
case ",$got," in
    *,ro,*) ;;
    *) fail "/work mount" ro "${got:-unmounted}" ;;
esac

got=$(mount_field /tmp 3)
[ "$got" = tmpfs ] || fail "/tmp type" tmpfs "${got:-unmounted}"

got=$(mount_field /tmp 4 | awk -F, '{
    for (i = 1; i <= NF; i++) {
        if ($i !~ /^size=/) continue
        v = substr($i, 6); u = substr(v, length(v)); m = 1
        if (u == "k") m = 1024
        else if (u == "m") m = 1048576
        else if (u == "g") m = 1073741824
        if (m > 1) v = substr(v, 1, length(v) - 1)
        if (v ~ /^[0-9]+$/) printf "%.0f", v * m
        else printf "bad"
    }
}')
[ "$got" = "$WRKHSE_EXPECT_TMP_BYTES" ] \
    || fail "/tmp size" "$WRKHSE_EXPECT_TMP_BYTES" "${got:-none}"

exec "$@"