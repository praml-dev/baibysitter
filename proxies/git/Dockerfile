FROM golang:1.25-bookworm AS build
WORKDIR /src
COPY go.mod main.go response.go ./
RUN CGO_ENABLED=0 go build -trimpath -o /b9r-git-proxy .

FROM debian:13-slim AS workspace
RUN apt-get update \
    && apt-get install -y --no-install-recommends git \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /b9r-git-proxy /usr/local/bin/b9r-git-proxy
RUN git config --system core.sshCommand '/usr/local/bin/b9r-git-proxy client' \
    && git config --system ssh.variant simple
WORKDIR /work

FROM debian:13-slim AS proxy
ARG B9R_GIT_UID=10001
RUN apt-get update \
    && apt-get install -y --no-install-recommends openssh-client \
    && rm -rf /var/lib/apt/lists/*
RUN if ! getent passwd "$B9R_GIT_UID" >/dev/null; then \
        useradd --no-create-home --uid "$B9R_GIT_UID" --gid nogroup gitproxy; \
    fi
USER $B9R_GIT_UID
COPY --from=build /b9r-git-proxy /usr/local/bin/b9r-git-proxy
ENTRYPOINT ["/usr/local/bin/b9r-git-proxy", "serve"]
