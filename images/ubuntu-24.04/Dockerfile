FROM docker.io/library/node:24-bookworm-slim AS node
FROM docker.io/library/ubuntu:24.04 AS runtime-base

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash ca-certificates coreutils docker.io fd-find passwd ripgrep tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/* \
    && if getent passwd ubuntu >/dev/null; then userdel --remove ubuntu; fi \
    && if getent group ubuntu >/dev/null; then groupdel ubuntu; fi

# A second nested Docker daemon needs the runtime, not the agent toolchain.
# Keep the normal workspace bootstrap on the same cached package base.
FROM runtime-base AS dind-diagnostic
COPY default-rootfs/usr/local/bin/b9r-dind /usr/local/bin/b9r-dind
COPY default-rootfs/etc/b9r/image.d/10-apt default-rootfs/etc/b9r/image.d/20-skeleton /etc/b9r/image.d/
# Legacy builders visit unused earlier stages, too. Only diag passes this
# separate epoch, so a normal workspace build never refreshes this branch.
ARG B9R_DIAGNOSTIC_UPDATE_EPOCH
RUN /etc/b9r/image.d/20-skeleton bootstrap \
    && if [ -n "$B9R_DIAGNOSTIC_UPDATE_EPOCH" ]; then \
        LC_ALL=C DEBIAN_FRONTEND=noninteractive /etc/b9r/image.d/10-apt update \
        && apt-get clean \
        && rm -rf /var/lib/apt/lists/*; \
    fi
LABEL dev.baibysitter.dind-diagnostic=true
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-dind", "start"]

FROM runtime-base AS bootstrap
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm

COPY default-rootfs/ /
RUN b9r-image bootstrap

FROM bootstrap AS workspace
ARG B9R_UPDATE_EPOCH
RUN b9r-image update

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-dind", "start"]
