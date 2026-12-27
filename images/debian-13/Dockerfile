FROM docker.io/library/node:24-bookworm-slim AS node
FROM docker.io/library/debian:13

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates docker.io docker-cli fd-find ripgrep tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm

COPY default-rootfs/ /
RUN /bin/sh /bootstrap.sh && rm /bootstrap.sh

ARG B9R_UPDATE_EPOCH
RUN /usr/local/bin/b9r-refresh-image

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-dind", "start"]
