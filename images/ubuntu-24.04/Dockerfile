FROM docker.io/library/ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash ca-certificates coreutils docker.io passwd tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps xz-utils \
    && rm -rf /var/lib/apt/lists/* \
    && if getent passwd ubuntu >/dev/null; then userdel --remove ubuntu; fi \
    && if getent group ubuntu >/dev/null; then groupdel ubuntu; fi

COPY workspace-dind.sh /usr/local/bin/b9r-dind
RUN chmod 755 /usr/local/bin/b9r-dind \
    && ln -s /run/b9r-dind/docker.sock /run/docker.sock

COPY pi/install-node.sh /opt/b9r-pi/install-node.sh
RUN sh /opt/b9r-pi/install-node.sh

COPY pi/ /opt/b9r-pi/
ARG B9R_PI_REFRESH
RUN test -n "$B9R_PI_REFRESH" && sh /opt/b9r-pi/install.sh

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-dind", "start"]
