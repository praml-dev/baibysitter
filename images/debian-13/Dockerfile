FROM debian:13

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates docker.io docker-cli tini \
    && rm -rf /var/lib/apt/lists/*

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/sbin/dockerd", "--host=unix:///var/run/docker.sock"]
