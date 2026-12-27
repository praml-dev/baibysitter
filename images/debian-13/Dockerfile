FROM docker.io/library/node:24-bookworm-slim AS node
FROM docker.io/library/debian:13

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates docker.io docker-cli fd-find ripgrep tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

COPY default-rootfs/ /
RUN /bin/sh /bootstrap.sh && rm /bootstrap.sh

COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && npm install -g --ignore-scripts --engine-strict --no-audit --no-fund \
        @earendil-works/pi-coding-agent @openai/codex \
    && pi --version \
    && codex --version \
    && npm cache clean --force

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-dind", "start"]
