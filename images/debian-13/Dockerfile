FROM docker.io/library/debian:13 AS bootstrap

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates docker.io docker-cli fd-find git openssh-client ripgrep sudo tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

ENV PATH="/opt/nvm/current/bin:$PATH"

COPY default-rootfs/ /tmp/b9r-rootfs/
RUN /tmp/b9r-rootfs/usr/local/bin/b9r-image bootstrap

FROM bootstrap AS workspace
ARG B9R_UPDATE_EPOCH
RUN test -x /usr/bin/b9r-git-proxy \
    || { echo 'Git proxy binary is missing. Run b9r setup or b9r update.' >&2; exit 1; }
RUN b9r-image update

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-workspace-helper", "start"]
