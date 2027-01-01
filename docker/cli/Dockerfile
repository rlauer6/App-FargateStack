FROM debian:trixie-slim AS builder

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       perl libperl-dev build-essential \
       curl ca-certificates libssl-dev libexpat1-dev libxml2-dev libzip-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

ARG CPAN_MIRROR=https://cpan.openbedrock.net/orepan2

# cpm is a single file. To upgrade, change the version and the checksum.
ARG CPM_VERSION=v1.1.7
ARG CPM_SHA256=7375479d039ed1fc97e79e6a333b72e5536247d6fd52ca7e2aac16b0142da959
RUN curl -fsSL -o /usr/local/bin/cpm "https://raw.githubusercontent.com/skaji/cpm/$CPM_VERSION/cpm" \
    && echo "$CPM_SHA256  /usr/local/bin/cpm" | sha256sum -c - \
    && chmod 0755 /usr/local/bin/cpm

COPY App-FargateStack.tar.gz /tmp/App-FargateStack.tar.gz
RUN cpm install --show-build-log-on-failure --local-lib-contained /opt/app-fargatestack \
       --resolver "02packages,$CPAN_MIRROR" --resolver metadb \
       /tmp/App-FargateStack.tar.gz

FROM debian:trixie-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       perl ca-certificates docker-cli \
       libssl3t64 libexpat1 libxml2 libzip5 zlib1g tzdata \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /opt/app-fargatestack /opt/app-fargatestack

ENV AFS_CONTAINER=1
ENV PERL5LIB=/opt/app-fargatestack/lib/perl5
ENV PATH=/opt/app-fargatestack/bin:$PATH

# Fail the image build if the installed application cannot load.
RUN app-fargatestack version

WORKDIR /work
ENTRYPOINT ["app-fargatestack"]
