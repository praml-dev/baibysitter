FROM golang:1.25-bookworm AS git-client
WORKDIR /src
COPY git-proxy/go.mod git-proxy/*.go ./
RUN CGO_ENABLED=0 go build -trimpath -o /b9r-git-proxy .

FROM docker.io/library/ubuntu:24.04 AS bootstrap

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash ca-certificates coreutils docker.io fd-find passwd ripgrep sudo tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/* \
    && if getent passwd ubuntu >/dev/null; then userdel --remove ubuntu; fi \
    && if getent group ubuntu >/dev/null; then groupdel ubuntu; fi

ENV PATH="/opt/nvm/current/bin:$PATH"

COPY default-rootfs/ /tmp/b9r-rootfs/
RUN /tmp/b9r-rootfs/usr/local/bin/b9r-image bootstrap

FROM bootstrap AS workspace
ARG B9R_UPDATE_EPOCH
RUN b9r-image update
COPY --from=git-client /b9r-git-proxy /usr/local/bin/b9r-git-proxy

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-workspace-helper", "start"]
