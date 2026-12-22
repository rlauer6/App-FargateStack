FROM debian:trixie-slim AS runtime

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       perl \
       apache2 \
       libapache2-mod-perl2 \
       libapache2-mod-apreq2 \
       libapache2-request-perl \
       ca-certificates \
    && rm -rf /var/lib/apt/lists/*

RUN a2dismod mpm_event \
    && a2enmod mpm_prefork cgi rewrite actions perl

COPY apache2.conf /etc/apache2/apache2.conf
COPY 000-default.conf /etc/apache2/sites-available/000-default.conf

RUN apache2ctl configtest

CMD ["/usr/sbin/apache2ctl", "-D", "FOREGROUND"]

# Development and build environment
FROM runtime AS builder

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       build-essential \
       automake \
       cpanminus \
       curl \
       git \
       gnupg \
       apache2-dev \
       libapache2-mod-perl2-dev \
       libapreq2-dev \
       libapr1-dev \
       libaprutil1-dev \
       libssl-dev \
       libperl-dev \
       libexpat1-dev \
       libzip-dev \
    && rm -rf /var/lib/apt/lists/*

RUN cpanm --notest ExtUtils::XSBuilder::ParseSource

# Default to the lightweight runtime
FROM runtime AS final
