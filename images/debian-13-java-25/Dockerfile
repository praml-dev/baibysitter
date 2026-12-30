FROM docker.io/library/debian:13 AS bootstrap

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates docker.io docker-cli fd-find git ripgrep sudo tini \
        bind9-dnsutils curl iproute2 iputils-ping netcat-openbsd procps \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

COPY --chmod=0644 debian-13-java-25/adoptium.asc /etc/apt/keyrings/adoptium.asc
RUN printf '%s\n' 'deb [signed-by=/etc/apt/keyrings/adoptium.asc] https://packages.adoptium.net/artifactory/deb trixie main' \
        > /etc/apt/sources.list.d/adoptium.list \
    && apt-get -o APT::Update::Error-Mode=any update \
    && apt-get install -y --no-install-recommends temurin-25-jdk \
    && apt-get install -y --no-install-recommends maven \
    && rm -rf /var/lib/apt/lists/*

ENV PATH="/opt/nvm/current/bin:$PATH"

COPY default-rootfs/ /tmp/b9r-rootfs/
RUN /tmp/b9r-rootfs/usr/local/bin/b9r-image bootstrap

FROM bootstrap AS workspace
ARG B9R_UPDATE_EPOCH
RUN b9r-image update

COPY --chmod=0755 debian-13-java-25/maven-start /usr/local/bin/b9r-maven-start
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/b9r-maven-start"]
