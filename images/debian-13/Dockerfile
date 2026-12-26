FROM docker.io/library/node:24-bookworm-slim AS node
FROM docker.io/library/debian:13

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates docker.io docker-cli tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && rm -rf /var/lib/apt/lists/*

COPY pi/settings.json pi/auth.json pi/models.json /etc/skel/.pi/agent/
COPY pi/bashrc /tmp/b9r-pi-bashrc
RUN cat /tmp/b9r-pi-bashrc >> /etc/skel/.bashrc \
    && rm /tmp/b9r-pi-bashrc \
    && chmod 600 /etc/skel/.pi/agent/auth.json

COPY workspace-dind.sh /usr/local/bin/b9r-dind
RUN chmod 755 /usr/local/bin/b9r-dind \
    && ln -s /run/b9r-dind/docker.sock /run/docker.sock

COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && npm install -g --ignore-scripts --engine-strict --no-audit --no-fund @earendil-works/pi-coding-agent \
    && pi --version \
    && npm cache clean --force

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-dind", "start"]
