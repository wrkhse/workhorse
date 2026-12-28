# Philosophy

## What code should be in the age of agents

Agents make it cheap to generate code.
Now, the quality of code is non-deterministic.

No matter what Boris Cherny says, coding is **not solved**.

So how do we leverage the power of agents without giving in to the issues?

## How I build

Four principles run through every project here.

**Think top-down, build bottom-up.**

I design from what a project is for down to its concrete API, and I do it in
issues. One master issue holds the shape. Each sub-issue goes deep on one
problem and carries a code outline, so the direction gets judged before any
code exists. Building goes the other way: one sub-issue per pull request, the
smallest working piece first, and every piece grows from things that already
work.

> Prior art: Niklaus Wirth, "Program Development by Stepwise Refinement"
> (CACM, 1971); Gall's law (John Gall, _Systemantics_): "A complex system that
> works is invariably found to have evolved from a simple system that worked.
> A complex system designed from scratch never works and cannot be patched up
> to make it work."

**Never trust, always verify.**

Nothing is done just because someone says it is, me or an agent. Data gets
checked once, where it enters, by a schema, and from then on it is a type the
code can rely on. What matters gets proven: property tests, proofs where they
fit, mutation testing. atelier's gates are the model: every check runs in a
contained environment, and nothing lands until they all pass. A feature is
done when a recording shows it working end to end. Every pull request gets an
independent review and CI before it merges.

> Prior art: Alexis King, "Parse, don't validate" (2019); zero trust's "never
> trust, always verify".

**Suckless.**

Every project has an indivisible core: the one thing it does, the part you
can't remove without the project stopping being itself, and the part that can
be extended without end. I strip the core until nothing more can go.
Everything else is built outward and plugs into it. Extensions load at run
time, and connections are how people, programs and agents reach it. In
sourcefed, a Rust plugin declares an event hook; barn runs its scripted logic
in a stall, while tack connects it to the CLI and agents.

```mermaid
flowchart TB
    subgraph Connect["Connections: CLI, client, MCP, agent tools"]
        subgraph Extend["Extensions: sources, plugins, modules"]
            subgraph Core["Core: the one job"]
                C["the core"]
            end
        end
    end
```

This is how I think about each project's design, including pieces that are
not built yet:

| Project   | Core                                                                                        | Extensions                                                                     | Connections                                                   | Status                                                                         |
| --------- | ------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ | ------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| tack      | a universal agent adapter: one plugin, every harness                                        | tools, hooks, background work and Lua scripts                                  | adapters for Claude Code, OpenCode, Codex and Pi; MCP and CLI | rewritten in Blood; all four adapters work                                     |
| barn      | a sandbox and runtime-stall engine                                                          | typed stalls and per-plugin config, Luau and JavaScript runtimes               | tack connects to barn; `control` JSON-RPC; listeners; CLI     | slice 1 in progress (#21); runtime stalls planned (#23)                        |
| sourcefed | a source event manager: takes in events from every source and feeds them on                 | Rust-defined sources and hooks with scripted logic, including Chauffeur triage | tack: agent tools, MCP, CLI, client                           | TypeScript version live; sourcefed-core prerelease core-v0.1.0-rc.1 (#86 open) |
| Chauffeur | a judgment engine: classifies or judges input against the schema and parameters you give it | rules, rulebooks, judges and Rust-defined plugins with scripted logic          | tack: harness adapters, CLI, `ask_chauffeur`; sourcefed hooks | Rust core in progress (#57)                                                    |
| atelier   | fast contained CI, a versioned results file, one check per gate                             | presets write results; opt-in apps read them or request runs via sourcefed     | agents through tack; moon and GitHub checks                   | presets shipped (#87); metrics (#88) and review (#89) open                     |

tack is how tools reach agents: sourcefed and Chauffeur are tools built on tack,
so their connections are the ones tack builds. atelier's core runs contained CI
with a versioned results file, one check per gate and affected-only gates, on a
digest-pinned image with main-only caches, sharding, cancellation of superseded
runs and tracked CI timing. Presets write results; opt-in apps read them or
request runs through sourcefed, each with its own permissions: metrics history,
visualizer, review, docs gate and sweep, simplify, builder. atelier has no plugins;
agents reach it through tack. The design is in
[atelier#1](https://github.com/wrkhse/atelier/issues/1).

Rust defines and guarantees; only logic is scripted; barn runs it; tack connects it.

The plugin boundary design is in
[workhorse#55](https://github.com/wrkhse/workhorse/issues/55),
[barn#23](https://github.com/wrkhse/barn/issues/23),
[tack#23](https://github.com/wrkhse/tack/issues/23) and
[tack#89](https://github.com/wrkhse/tack/issues/89). It will not be
built as written.

**Decided on 2026-12-28:** sourcefed, Chauffeur and atelier will be rewritten in
[Blood](https://github.com/anomalyco/blood) as tack plugins, each in its own
repository. tack itself is already written in Blood and does not use barn. This
replaces the boundary described below, with its Rust plugins and barn stalls.
tack's repository holds the first Blood versions of sourcefed and Chauffeur,
which will move to their own repositories. The rewrite has not started in those
three repositories, so the table above still describes their current code.

Plugins are defined in Rust; each project has its own plugin crate. The
project's Core implements the stall library's Core trait with `install` and
an async `handle` using a mutable `Cx`. barn runs `Stall<C: Core>` with the
project's Core.

barn is the sole daemon and owns instance state, sandboxing, runtimes, grants,
secrets, limits, reload and placement. Its workspace packages are host, stall,
config, luau, js and exec. The config runtime reads TOML, JSON or YAML per
plugin instance. Luau and JavaScript are the logic runtimes. Each plugin
instance selects its runtimes and configuration format. The design requires
signed stall binaries. barn watches declared hot logic, retains
state across old and new VMs, and lets in-flight calls finish; structural
changes require a rebuild.

tack owns hook semantics, the five verdicts (allow, deny, rewrite, annotate
and drop), and a Rust Plugin builder with daemon, client, skills and transport
modules. It generates harness adapters and connects them to barn over one
framed channel. tack owns no state, VM or configuration parsing. Chauffeur's
triage plugin extends sourcefed through tack hooks.

Where things run in the planned boundary:

```mermaid
flowchart LR
    A["Agents<br/>OpenCode, Claude Code,<br/>Pi, Codex"] -->|"hooks"| T["tack<br/>generated adapters"]
    T -->|"framed channel"| B["barn daemon<br/>sandbox + state"]
    B -->|"runs"| Core
    subgraph Stall["Sandboxed typed stall"]
        Core["Rust typed Core"] -->|"executes"| Logic["Rust-declared logic<br/>Luau or JavaScript"]
    end
```

A planned event reaching an agent:

```mermaid
flowchart LR
    SRC["Sources: GitHub, Jira,<br/>Slack, timers, feeds"] --> SF["sourcefed"]
    SF --> EB["eventBefore<br/>tack hook"]
    EB --> CH["Chauffeur triage<br/>in barn"]
    CH -->|"drop"| Drop["event dropped"]
    CH -->|"deliver or annotate"| T["tack"]
    T --> AG["agent session"]
```

A pull request through atelier:

```mermaid
flowchart LR
    PR["pull request"] --> AP["atelier presets<br/>moon ci in CI"]
    AP --> CK["one check per gate,<br/>metrics, agent review"]
    CK --> FB["findings via<br/>sourcefed"]
    FB --> W["worker agent"]
    W --> FIX["fix and push"]
```

> Prior art: the suckless.org philosophy, "simplicity, clarity and frugality"
> and "Designing simple and elegant software is far more difficult than
> letting ad-hoc or over-ambitious features obscure the code over time.";
> Jochen Liedtke's minimality principle ("On µ-Kernel Construction", SOSP
> 1995): "A concept is tolerated inside the microkernel only if moving it
> outside the kernel, i.e. permitting competing implementations, would
> prevent the implementation of the system's required functionality.";
> Bertrand Meyer's open–closed principle: open for extension, closed for
> modification.

**Build atomic.**

Suckless is about what goes in the core; this is about how every piece is
cut. Each piece does one job and owns a hard boundary (a crate, a module, a
package), decoupled from the rest, so it can be understood, replaced and
tested on its own. Hard boundaries make a project easier for a person to
reason about, and far easier for an agent, which only sees a small part at a
time. The reasoning is in [Code separation](#design-a-framework) below.

> Prior art: Doug McIlroy's Unix philosophy (Bell System Technical Journal,
> 1978): "Write programs that do one thing and do it well. Write programs to
> work together."; David Parnas, "On the Criteria To Be Used in Decomposing
> Systems into Modules" (CACM, 1972); the single-responsibility principle
> (Robert C. Martin, _Clean Code_).

## Family direction

The following selection design is planned.
The Rust core API is the source of truth for selectable check kinds: proofs by
kind, mutation tests, fuzz testing and swarm testing. Each kind enables or
disables on its own. Rust declares the CLI and discoverable kinds; the CLI
exposes that same API.

The registry lists the kinds the API exposes, so CLI and logic authors can
discover them. barn runs declared Luau selection logic, and tack connects it.
TOML is an optional layer on top of the programmatic API.

## Design a framework

As a framework author myself, I noticed a couple things from both building and how users use a framework.

1. **Code separation**
   From building, I realised that how much ever you WANT to separate concerns, unless you fully know what you want to build and how to build it, your perfectly separated "sections" will have cross-contamination.
   So, does that mean to completely abandon the idea? HECK NO. In fact, make the boundaries harder and clearer. The best thing about LLMs is that they allow you to cut yourself quicker so you have more time to recover.

One thing that I realised with building frameworks is that proper code separation allows the code to be self-descriptive, cleaner, and lot less headache to deal with, if done the right way.

Go and Rust have it figured it out with the crate and module separation, but Typescript is a lot more confusing with their monorepo situation. Unless you make it a separate publishable package, it's really difficult to create a separate package / module for a certain purpose. But once you do it, you know exactly what that package is for and what should live there. Architecture becomes a lot cleaner, and you have happy days.

If you use an interpreted language, you might suffer from performance issues, and overall, a bundle increase.

2. **Make it diffcult to make the wrong decisions**
   When building out the framework, I noticed that if you give the developer too many options / too much freedom they often most likely make the worst decision possible. This is why Go / Rust became so popular. They made it really diffcult to make wrong decisions. You would have to think through your decision, and more often than not, you land in the right place.

Too much freedom is not good.

### How do agents fit in?

Agents are like humans, but much less perceptive. They miss the larger picture and they can often focus on the wrong details. We do it too, but we learn from our mistakes. Agents might get there in time, but not right now.

So what makes something easier for humans to implement, makes it REALLY easy for agents to implement.
What's easy for humans to mess up in, agents mess up even more.

Most coding philosophies and practices written over time like TigerStyle were written ensure that the human developer make as little mistakes as possible.

It seems like we're in an age of rediscovery of these practices. ASD-STE100, Clean Code; these have become so much more important now because of this.

But mine are these: componentize / modularize code, stricter API.

Also, this does not make agents do hidden work. Whatever an agent is doing should be viewable and tweakable by a human.
