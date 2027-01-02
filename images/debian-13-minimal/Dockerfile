FROM docker.io/library/debian:13 AS bootstrap

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates docker.io docker-cli git openssh-client sudo tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && rm -rf /var/lib/apt/lists/*

COPY default-rootfs/usr/local/bin/ /tmp/b9r-rootfs/usr/local/bin/
COPY default-rootfs/etc/sudoers.d/ /tmp/b9r-rootfs/etc/sudoers.d/
COPY default-rootfs/etc/skel/.config/b9r/bashrc /tmp/b9r-rootfs/etc/skel/.config/b9r/bashrc
COPY default-rootfs/etc/b9r/image.d/bootstrap/15-sudo default-rootfs/etc/b9r/image.d/bootstrap/20-skeleton /tmp/b9r-rootfs/etc/b9r/image.d/bootstrap/
COPY default-rootfs/etc/b9r/image.d/scripts/10-apt /tmp/b9r-rootfs/etc/b9r/image.d/scripts/
COPY debian-13-minimal/rootfs/ /tmp/b9r-rootfs/
RUN /tmp/b9r-rootfs/usr/local/bin/b9r-image bootstrap

FROM bootstrap AS workspace
ARG B9R_UPDATE_EPOCH
RUN b9r-image update

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-workspace-helper", "start"]
