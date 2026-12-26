FROM docker.io/library/node:24-bookworm-slim AS node
FROM docker.io/library/debian:13

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates docker.io docker-cli tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps util-linux \
    && rm -rf /var/lib/apt/lists/*

COPY workspace-dind.sh /usr/local/bin/b9r-dind
COPY workspace-shell.sh /usr/local/bin/b9r-workspace-shell
COPY pi-provision.mjs /usr/local/bin/b9r-pi-provision.mjs
RUN chmod 755 /usr/local/bin/b9r-dind /usr/local/bin/b9r-workspace-shell \
    && ln -s /run/b9r-dind/docker.sock /run/docker.sock

COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && npm install -g --ignore-scripts --engine-strict --no-audit --no-fund @earendil-works/pi-coding-agent \
    && pi --version \
    && npm cache clean --force

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-dind", "start"]
