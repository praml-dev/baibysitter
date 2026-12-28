FROM docker.io/library/node:24-bookworm-slim AS node
FROM docker.io/library/ubuntu:24.04 AS bootstrap

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash ca-certificates coreutils docker.io fd-find passwd ripgrep tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/* \
    && if getent passwd ubuntu >/dev/null; then userdel --remove ubuntu; fi \
    && if getent group ubuntu >/dev/null; then groupdel ubuntu; fi

COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm

# Normalize permissions before merging; installed checkouts use umask 077.
COPY default-rootfs/ /tmp/b9r-rootfs/
RUN chmod -R a+rX /tmp/b9r-rootfs \
    && cp -R /tmp/b9r-rootfs/. / \
    && rm -rf /tmp/b9r-rootfs \
    && b9r-image bootstrap

FROM bootstrap AS workspace
ARG B9R_UPDATE_EPOCH
RUN b9r-image update

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-dind", "start"]
