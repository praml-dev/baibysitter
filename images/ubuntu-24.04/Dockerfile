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

COPY pi/ /opt/b9r-pi/
ARG B9R_PI_REFRESH
# Accept Node and Pi; decline shell profile changes and starting Pi now.
RUN test -n "$B9R_PI_REFRESH" \
    && mkdir -p /tmp/b9r-pi-home \
    && printf 'y\n\nn\nn\n' | env HOME=/tmp/b9r-pi-home TERM=dumb \
        XDG_DATA_HOME=/opt/b9r-pi PI_CODING_AGENT_DIR=/opt/b9r-pi/upstream \
        timeout 180s script -qefc 'bash -o pipefail -c "curl -fsSL https://pi.dev/install.sh | sh"' /dev/null \
    && curl -fsSL --retry 3 https://codeload.github.com/praml-dev/skills/tar.gz/refs/heads/main -o /tmp/b9r-skills.tar.gz \
    && sh /opt/b9r-pi/install.sh \
    && rm -rf /tmp/b9r-pi-home /tmp/b9r-skills.tar.gz

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-dind", "start"]
