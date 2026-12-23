FROM debian:trixie-slim AS builder

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       perl \
       cpanminus \
       make \
       gcc \
       libc6-dev \
       ca-certificates \
    && rm -rf /var/lib/apt/lists/*

RUN cpanm --notest --local-lib-contained /usr/src/app/local \
    Log::Log4perl \
    Log::Log4perl::Layout::JSON \
    Readonly

# Runtime
FROM debian:trixie-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends perl \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /usr/src/app/local /usr/src/app/local
COPY HelloWorld.pl /usr/local/bin/HelloWorld.pl
COPY EFSProbe.pl /usr/local/bin/EFSProbe.pl

ENV PERL5LIB=/usr/src/app/local/lib/perl5

CMD ["perl", "/usr/local/bin/HelloWorld.pl"]
