FROM debian:13-slim AS proxy
ARG B9R_GIT_UID=10001
RUN apt-get update \
    && apt-get install -y --no-install-recommends openssh-client \
    && rm -rf /var/lib/apt/lists/*
RUN if ! getent passwd "$B9R_GIT_UID" >/dev/null; then \
        useradd --no-create-home --uid "$B9R_GIT_UID" --gid nogroup gitproxy; \
    fi
USER $B9R_GIT_UID
COPY images/default-rootfs/usr/bin/b9r-git-proxy /usr/bin/b9r-git-proxy
ENTRYPOINT ["/usr/bin/b9r-git-proxy", "serve"]
