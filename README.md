# Workhorse

Workhorse brings its family of project documentation together in a
[docs hub](https://workhorse-docs.stevenjpx2.workers.dev/) and
[deck](https://workhorse-docs.stevenjpx2.workers.dev/deck/).

**Status:** the hub and deck are live on `main`. Workhorse builds the
[VitePress](https://vitepress.dev) site from its own checkout and pulls each
project's pages from the branch [`hub.config.ts`](hub.config.ts) names:
Chauffeur from `v2`, the other projects from `main`. It deploys the
`workhorse-docs` Worker, and the deck is served at `/deck`.

Workhorse is documentation, not product code. The core / extensions /
connections map in [PHILOSOPHY.md](PHILOSOPHY.md) describes the projects the
hub documents; Workhorse itself builds and publishes their pages.

- [How it fits](https://workhorse-docs.stevenjpx2.workers.dev/how-it-fits)
- [Philosophy](PHILOSOPHY.md) and [Rant](RANT.md)
- [Repository standards](docs/repository-standards.md)
- [Site README](site/README.md)
