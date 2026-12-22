FROM debian:trixie-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       perl perl-doc libperl-dev cpanminus build-essential automake \
       ca-certificates curl git less vim-tiny gnupg unzip \
       libssl-dev libexpat1-dev libxml2-dev libzip-dev zlib1g-dev \
       docker-cli docker-buildx \
    && rm -rf /var/lib/apt/lists/*

ARG CPAN_MIRROR=https://cpan.openbedrock.net/orepan2

RUN cpanm --notest --mirror-only --mirror "$CPAN_MIRROR" --mirror https://cpan.metacpan.org \
       CPAN::Maker::Bootstrapper App::cpm Markdown::Render Perl::Critic Perl::Tidy \
    && rm -rf /root/.cpanm

WORKDIR /work
CMD ["/bin/bash"]
