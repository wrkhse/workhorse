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
and the `docker` CLI. Build the image once:

```bash
docker --context kiri build -t wrkhse-check:rust tools/wrkhse-check
```

The base image is `rust:1-bookworm`, pinned by digest in the
[Dockerfile](Dockerfile), with clippy and rustfmt added. To bump the base, read
the new digest, replace it in the Dockerfile and rebuild:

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
after `Cargo.lock` changes. Every other kind runs offline and fails until the
crates it needs are cached.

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

## Exit codes

| Code    | Meaning                                       |
| ------- | --------------------------------------------- |
| 0       | The check passed                              |
| 2       | Usage or configuration error                  |
| 70      | The sandbox preflight failed in the container |
| 75      | Queue timeout: no free slot in time           |
| 124     | The check hit its time limit                  |
| 128 + n | Interrupted by signal n                       |
| 1       | Any other failure, such as a missing image    |

A check that runs and fails returns the container's own code, such as 101 from
a failing cargo command.

## The sandbox

| Control         | Value                                        |
| --------------- | -------------------------------------------- |
| Network         | none, except `fetch`, which uses a bridge    |
| Memory and swap | 8 GB each                                    |
| CPUs            | 6, with `CARGO_BUILD_JOBS` 6                 |
| Processes       | 1024                                         |
| Capabilities    | `--cap-drop ALL`, `no-new-privileges`        |
| User            | uid 10001                                    |
| Repository      | read-only at `/work`                         |
| Build output    | a volume for each repo, at `/target`         |
| Crate cache     | registry and git volumes shared by all repos |
| `/tmp`          | 2g tmpfs                                     |
| Docker socket   | not mounted                                  |
| Image pulls     | `--pull never`                               |
| Lifecycle       | explicit create, start, wait and rm          |

Each run removes its container. Labelled containers older than one hour, left
by a wrapper that was killed hard, are pruned at the start of the next run.

### The preflight

Before cargo runs, the container checks its own limits and exits 70 if any
differs from what the wrapper asked for:

- `memory.max`, `pids.max` and `cpu.max`
- the bounding and effective capability sets, both empty
- `NoNewPrivs`, which must be 1
- for the offline kinds, that `lo` is the only network interface

This matters because kiri skips a cgroup limit with only a warning when the
controller file is missing. See the "Limits and security" row of the kiri
README and `write_control` in `crates/kiri-init/src/linux/cgroup.rs`.

## CI

The [wrkhse-check workflow](../../.github/workflows/wrkhse-check.yml) runs
[test-e2e.sh](test-e2e.sh) on an Ubuntu runner with
`WRKHSE_CHECK_CONTEXT=default` and `WRKHSE_CHECK_CPUS=4`, because runners have
4 vCPUs. It proves:

- usage and configuration errors exit 2
- an offline `check` before `fetch` fails
- after `fetch`, `fmt`, `check`, `clippy` and `test` pass on the
  [fixture](fixture), whose tests prove there is no network and the repo is
  read-only
- a full queue exits 75 with `queue timeout`
- no labelled containers remain

Three environment variables tune a run. Each may only lower a limit.

| Name                         | Allowed           | Default |
| ---------------------------- | ----------------- | ------- |
| `WRKHSE_CHECK_CONTEXT`       | `kiri`, `default` | `kiri`  |
| `WRKHSE_CHECK_CPUS`          | 1 to 6            | 6       |
| `WRKHSE_CHECK_QUEUE_TIMEOUT` | 1 to 900 seconds  | 900     |

## Limits and risks

- Build scripts, proc-macros and tests run inside the container. Under kiri it
  is a VM-backed container, not a separate VM for each run.
- The registry and git caches are shared across repos.
- A hard-killed wrapper leaves its slot held until the container stops at its
  time limit.
- CI uses Docker, not kiri, so the first kiri run is the first real test on
  the Mac.

## Inner docs

[wrkhse-check](wrkhse-check) · [Dockerfile](Dockerfile) ·
[preflight.sh](preflight.sh) · [test-e2e.sh](test-e2e.sh)
