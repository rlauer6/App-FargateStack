FROM debian:trixie-slim AS builder

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       perl libperl-dev cpanminus build-essential \
       curl ca-certificates libssl-dev libexpat1-dev libxml2-dev libzip-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

ARG CPAN_MIRROR=https://cpan.openbedrock.net/orepan2

COPY App-FargateStack.tar.gz /tmp/App-FargateStack.tar.gz
RUN cpanm --notest --local-lib-contained /opt/app-fargatestack \
       --mirror-only --mirror "$CPAN_MIRROR" --mirror https://cpan.metacpan.org \
       /tmp/App-FargateStack.tar.gz

FROM debian:trixie-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       perl ca-certificates docker-cli \
       libssl3t64 libexpat1 libxml2 libzip5 zlib1g \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /opt/app-fargatestack /opt/app-fargatestack

ENV AFS_CONTAINER=1
ENV PERL5LIB=/opt/app-fargatestack/lib/perl5
ENV PATH=/opt/app-fargatestack/bin:$PATH

# Fail the image build if the installed application cannot load.
RUN app-fargatestack version

WORKDIR /work
ENTRYPOINT ["app-fargatestack"]
