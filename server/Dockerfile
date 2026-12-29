# Builds the Kea sync server. From this folder: docker build -t kea-sync .
FROM swift:6.3-noble AS build
RUN apt-get update -q && apt-get install -yq --no-install-recommends libsqlite3-dev && rm -rf /var/lib/apt/lists/*
WORKDIR /build
COPY Package.swift Package.resolved ./
RUN swift package resolve --force-resolved-versions
COPY Sources ./Sources
# The package names a test target; its files are not needed here.
RUN mkdir -p Tests/KeaSyncTests && echo "" > Tests/KeaSyncTests/Empty.swift
RUN swift build -c release --product kea-sync --static-swift-stdlib && cp .build/release/kea-sync /kea-sync && strip /kea-sync

FROM ubuntu:24.04
RUN apt-get update -q && apt-get install -yq --no-install-recommends libsqlite3-0 tzdata && rm -rf /var/lib/apt/lists/* && mkdir -p /data
COPY --from=build /kea-sync /usr/local/bin/kea-sync
ENV KEA_SYNC_DATA=/data/kea-sync.sqlite PORT=8080
EXPOSE 8080
CMD ["kea-sync"]
