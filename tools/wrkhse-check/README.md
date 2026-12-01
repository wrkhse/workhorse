# wrkhse-check

`wrkhse-check` runs one cargo command for one repository in a throwaway kiri
container. At most two run at once, and workers never start containers
themselves: they call this command and read its exit code.

> [!WARNING]
> A local result is never evidence. CI at the final head is the proof. Until
> the owner approves otherwise, CI-only stays in force.

## Install and first setup

The engine is [kiri](https://github.com/libracoder/kiri), reached as
`docker --context kiri`. The wrapper needs `python3` (standard library only)
and the `docker` CLI.

The image carries a recipe label: the sha256 of the [Dockerfile](Dockerfile)
followed by [preflight.sh](preflight.sh). The wrapper refuses a missing or stale
image with exit 78 and prints the exact build command. Copy the printed one; it
has this form:

```bash
docker --context kiri build --build-arg WRKHSE_CHECK_RECIPE=<recipe> \
  -t wrkhse-check:rust tools/wrkhse-check
```

The base image is `rust:1-bookworm`, pinned by digest in the Dockerfile, with
clippy and rustfmt added. To bump the base, read the new digest, replace it in
the Dockerfile and rebuild with the command the wrapper prints:

```bash
curl -fsS https://hub.docker.com/v2/repositories/library/rust/tags/1-bookworm \
  | jq -r .digest
```

## Run a check

```bash
tools/wrkhse-check/wrkhse-check ~/Documents/Projects/wrkhse/barn clippy
```

The repository must be a Cargo repo (it has a `Cargo.toml`) below your home
directory, and its path must not pass through a hidden directory.

## Fill the crate cache

`fetch` is the only kind with network. Run it first for a repo, and again
after `Cargo.lock` changes. Every other kind runs offline and refuses with exit
78 until `fetch` has created the caches.

`fetch` runs from `/` with `--manifest-path`, so the repo's
`.cargo/config.toml` is not read: cargo discovers config from the working
directory ([Hierarchical structure][cargo-config]). A repo's
`credential-process`, source replacement, proxy or `git-fetch-with-cli` never
reach the one networked kind.

`fetch` still trusts the manifest and `Cargo.lock`, which can name any git or
registry URL. It runs no build scripts.

[cargo-config]: https://doc.rust-lang.org/cargo/reference/config.html#hierarchical-structure

## Format, lint, check and test

| Kind     | Runs                                          | Limit  |
| -------- | --------------------------------------------- | ------ |
| `fetch`  | `cargo fetch --locked`                        | 600 s  |
| `fmt`    | `cargo fmt --all --check`                     | 300 s  |
| `clippy` | `cargo clippy --locked --offline --workspace` | 1800 s |
|          | `--all-targets -- -D warnings`                |        |
| `check`  | `cargo check --locked --offline --workspace`  | 1800 s |
|          | `--all-targets`                               |        |
| `test`   | `cargo test --locked --offline --workspace`   | 1800 s |

Anything else exits 2, `cargo-mutants` included: mutation runs are CI-only.

## Wait for a slot

Two slots exist. When both are busy, the command waits up to 900 seconds and
then exits 75 with the holders listed. Waiters are not served in order: each
polls for a free slot, and whichever polls first after one frees takes it.

A crate cache lock follows the slot. `fetch` takes it exclusive and the offline
kinds take it shared, because cargo's own package-cache lock lives inside each
container and cannot coordinate them. A busy lock waits within the same 900
second deadline as the slot, then exits 75 with `crate cache busy: …`.

## Interrupt a run

A signal (SIGINT, SIGTERM or SIGHUP) only sets a flag. The wrapper acts on it at
safe points: while it polls for the slot and the cache lock, before it creates
the container, and every 0.5 seconds while the check runs. Cleanup is therefore
never cut short: the container is killed and removed, `interrupted by signal N`
and the advisory banner print, and the exit code is 128 + N. The container's
name is on the `slot` line printed when the run starts.

The wrapper and the `docker container start --attach` child both hold the slot
and cache locks from before the container starts.

- If the attach child dies while the container still runs, the wrapper reports
  `attach client exited while container <name> was still <status>; no result`
  and exits 1. It kills and removes the container, then releases the slot. A
  result counts only when the engine reports the container exited.
- If the wrapper is killed hard (SIGKILL), the attach child keeps the slot until
  the container stops at its time limit.
- If both die, the slot frees while the container may run on until its
  in-container time limit. The next run prunes it once it has stopped and is an
  hour old.

## Exit codes

| Code    | Meaning                                                     |
| ------- | ----------------------------------------------------------- |
| 0       | The check passed                                            |
| 2       | Usage or configuration error                                |
| 70      | The sandbox preflight failed in the container               |
| 75      | Queue timeout: no free slot, or the crate cache is busy     |
| 78      | Image missing or stale, or crate cache not fetched          |
| 124     | The check hit its time limit                                |
| 137     | SIGKILL: the time limit's kill, or the out-of-memory killer |
| 128 + n | Interrupted by signal n                                     |
| 1       | Any other failure: missing `docker` CLI, attach client lost |

A 137 means one of two things, and the wrapper prints which from the engine's
`OOMKilled` record: the check ran past its limit and was killed after the 20
second grace, or it passed 8 GB and the out-of-memory killer ended it.

A check that runs and fails returns the container's own code, such as 101 from
a failing cargo command.

## The sandbox

| Control       | Value                                             |
| ------------- | ------------------------------------------------- |
| Network       | none, except `fetch`, which uses a bridge         |
| Memory        | 8 GB, with swap 0 (`--memory-swap` equals memory) |
| CPUs          | 6, with `CARGO_BUILD_JOBS` 6                      |
| Processes     | 1024                                              |
| Capabilities  | `--cap-drop ALL`, `no-new-privileges`             |
| User          | uid 10001                                         |
| Repository    | read-only at `/work`                              |
| Build output  | a volume for each repo, at `/target`              |
| Crate cache   | registry and git volumes shared by all repos      |
| Cache access  | read-only for every kind except `fetch`           |
| `/tmp`        | 2 GiB tmpfs                                       |
| Docker socket | not mounted                                       |
| Image pulls   | `--pull never`                                    |
| Lifecycle     | create, start with attach, then kill and rm       |

The caches are read-only for the offline kinds because `cargo fetch` unpacks
crates into `registry/src` and checks out git dependencies (cargo's
`src/ops/cargo_fetch.rs` `get_many` and `src/sources/registry/mod.rs`
`unpack_package`). One repo's build script cannot change sources another repo
compiles.

Each run removes its container. Labelled containers older than one hour, left
by a wrapper that was killed hard, are pruned at the start of the next run.

### The preflight

Before cargo runs, the container checks its own limits and exits 70 if any
differs from what the wrapper asked for:

- `memory.max`, `pids.max` and `cpu.max`
- no swap: `memory.swap.max` is 0, or no swap device exists when the file is
  absent
- the user is uid 10001
- the bounding and effective capability sets, both empty
- `NoNewPrivs`, which must be 1
- `/work` is mounted read-only
- `/tmp` is a 2 GiB tmpfs
- for the offline kinds, that `lo` is the only network interface

This matters because kiri skips a cgroup limit with only a warning when the
controller file is missing. See the "Limits and security" row of the kiri
README and `write_control` in `crates/kiri-init/src/linux/cgroup.rs`.

## On kiri

libracoder/kiri at f554149 shows support for `--memory`, `--memory-swap`,
`--cpus`, `--pids-limit`, `--cap-drop`, `--network none`, `--init`, `--user` and
`container prune --filter until`:

- `crates/kiri/src/daemon/api.rs`: `limits_from` and `caps_from`
- `crates/kiri/src/daemon/engine.rs`: the init field, `--init` and
  `HostConfig.Init`
- `crates/kiri-init/src/linux/container.rs`: `setuid` for `--user`,
  `PR_CAPBSET_DROP` and `CLONE_NEWNET`
- `crates/kiri/src/daemon/ops.rs`: `container_prune` filters `until` and
  `label`
- the kiri README, "Limits and security"

`--pull never` is a docker CLI option and needs no engine support.

Two behaviors are unproven on kiri: named-volume ownership on first use (the
image's uid 10001 directories copied into a new volume) and attach on start. CI
runs Docker, so the owner's first kiri run confirms them. The preflight refuses
a run whose limits kiri did not apply.

## CI

The [wrkhse-check workflow](../../.github/workflows/wrkhse-check.yml) runs
[test-e2e.sh](test-e2e.sh) on `ubuntu-24.04` with `WRKHSE_CHECK_CONTEXT=default`
and `WRKHSE_CHECK_CPUS=4`, because runners have 4 vCPUs. It proves:

- usage and configuration errors exit 2, including the default context outside
  CI and malformed numbers
- a stale image and a missing image each exit 78
- an offline run before `fetch` exits 78
- `fetch` succeeds although the [fixture](fixture)'s `.cargo/config.toml`
  names a dead proxy
- `fmt`, `check`, `clippy` and `test` then pass; the fixture's tests prove
  there is no network, and that the repo and the caches are read-only, each
  failing a write with EROFS
- a full queue exits 75 with `queue timeout`
- a busy crate cache lock exits 75 with `crate cache busy`
- a run timeout of 20 seconds on a slow fixture exits 124
- SIGINT in the middle of a run exits 130, prints the advisory banner and leaves
  no container
- killing a run's attach client exits 1, names the container in
  `attach client exited while container` and leaves no container
- no labelled containers remain

Exit 70 (a preflight mismatch) and exit 137 (out of memory) are not exercised in
CI, because forcing an unenforced limit or an 8 GB allocation on a hosted runner
is impractical. The preflight's fail-closed checks are the guard on kiri.

Four environment variables tune a run.

| Name                         | Allowed            | Default |
| ---------------------------- | ------------------ | ------- |
| `WRKHSE_CHECK_CONTEXT`       | `kiri`, `default`  | `kiri`  |
| `WRKHSE_CHECK_CPUS`          | 1 to 6             | 6       |
| `WRKHSE_CHECK_QUEUE_TIMEOUT` | 1 to 900 seconds   | 900     |
| `WRKHSE_CHECK_RUN_TIMEOUT`   | 1 to 1800, CI only | none    |

`WRKHSE_CHECK_CPUS` and `WRKHSE_CHECK_QUEUE_TIMEOUT` may only lower a limit.
Each takes plain ASCII digits, no more than its upper bound has, and then must
fall in its range; anything else exits 2.
`WRKHSE_CHECK_RUN_TIMEOUT` lowers each kind's time limit to the smaller of the
two, and exits 2 unless `CI=true`. `WRKHSE_CHECK_CONTEXT=default` switches to
the runner's own Docker engine and exits 2 unless `CI=true`.

## Limits and risks

- Build scripts, proc-macros and tests run inside the container. Under kiri it
  is a VM-backed container, not a separate VM for each run.
- The registry and git caches are shared across repos, read-only for every kind
  except `fetch`.
- A hard-killed wrapper leaves its slot held until the container stops at its
  time limit.
- CI uses Docker, not kiri, so the first kiri run is the first real test on
  the Mac.

## Inner docs

[wrkhse-check](wrkhse-check) · [Dockerfile](Dockerfile) ·
[preflight.sh](preflight.sh) · [test-e2e.sh](test-e2e.sh)
