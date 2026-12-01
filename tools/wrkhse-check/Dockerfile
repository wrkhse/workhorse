# Cargo sandbox for wrkhse-check. The wrapper refuses an image whose recipe
# label is not the sha256 of this Dockerfile followed by preflight.sh, and
# prints the exact build command, of this form:
# docker --context kiri build --build-arg WRKHSE_CHECK_RECIPE=<recipe> \
# -t wrkhse-check:rust tools/wrkhse-check
# The official rust image ships without clippy and rustfmt, and only the
# fetch kind has network, so both are added here. To bump the base, read
# the multi-arch index digest:
# curl -fsS https://hub.docker.com/v2/repositories/library/rust/tags/1-bookworm \
# | jq -r .digest
# then replace the digest below and rebuild with the command the wrapper
# prints.
FROM rust:1-bookworm@sha256:49b7b30d7c9511319995d1d5f6ad7a1859588064d6d8cb67dac487c548d71d86

ARG WRKHSE_CHECK_RECIPE
LABEL dev.wrkhse.check.recipe=$WRKHSE_CHECK_RECIPE

COPY preflight.sh /usr/local/bin/wrkhse-preflight

RUN rustup component add clippy rustfmt \
    && chmod 755 /usr/local/bin/wrkhse-preflight \
    && mkdir -p /target /work /usr/local/cargo/registry /usr/local/cargo/git \
    && chown 10001:10001 /target /usr/local/cargo \
        /usr/local/cargo/registry /usr/local/cargo/git

WORKDIR /work
