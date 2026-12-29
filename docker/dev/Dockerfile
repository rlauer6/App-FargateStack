FROM debian:trixie-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       perl perl-doc libperl-dev cpanminus build-essential automake \
       ca-certificates curl git less vim-tiny gnupg unzip \
       libssl-dev libexpat1-dev libxml2-dev libzip-dev zlib1g-dev \
       docker-cli docker-buildx \
    && rm -rf /var/lib/apt/lists/*

ARG CPAN_MIRROR=https://cpan.openbedrock.net/orepan2

# cpm is a single file. To upgrade, change the version and the checksum.
ARG CPM_VERSION=v1.1.7
ARG CPM_SHA256=7375479d039ed1fc97e79e6a333b72e5536247d6fd52ca7e2aac16b0142da959
RUN curl -fsSL -o /usr/local/bin/cpm "https://raw.githubusercontent.com/skaji/cpm/$CPM_VERSION/cpm" \
    && echo "$CPM_SHA256  /usr/local/bin/cpm" | sha256sum -c - \
    && chmod 0755 /usr/local/bin/cpm

RUN cpm install --global --show-build-log-on-failure \
       --resolver "02packages,$CPAN_MIRROR" --resolver metadb \
       CPAN::Maker::Bootstrapper App::cpm Markdown::Render Pod::Markdown Perl::Critic Perl::Tidy \
    && rm -rf /root/.perl-cpm

# The project has the build files that it needs. It does not matter if
# they came from another version of CMB.
ENV CMB_VERSION_DRIFT=ignore CMB_UPDATE_CHECK=off

COPY entrypoint /usr/local/bin/entrypoint
RUN chmod 755 /usr/local/bin/entrypoint

WORKDIR /work
ENTRYPOINT ["entrypoint"]
CMD ["/bin/bash"]
