FROM docker.io/library/node:24-bookworm-slim AS node
FROM docker.io/library/ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash ca-certificates coreutils docker.io fd-find passwd ripgrep tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/* \
    && if getent passwd ubuntu >/dev/null; then userdel --remove ubuntu; fi \
    && if getent group ubuntu >/dev/null; then groupdel ubuntu; fi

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
