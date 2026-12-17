FROM debian:trixie AS smoke

# Cro's pinned OpenSSL binding opens libssl.so by its unversioned name.
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libssl-dev \
 && rm -rf /var/lib/apt/lists/*

FROM smoke AS builder

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      build-essential ca-certificates curl git jq patch unzip xz-utils \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /src
