FROM debian:13

RUN apt-get update && apt-get install -y --no-install-recommends openssh-server \
    && rm -rf /var/lib/apt/lists/* /etc/ssh/ssh_host_* \
    && mkdir -p /run/sshd

ARG B9R_GIT_RELAY_UID
ARG B9R_GIT_RELAY_GID
RUN groupadd -o -g "$B9R_GIT_RELAY_GID" b9r-relay \
    && useradd -m -s /bin/sh -u "$B9R_GIT_RELAY_UID" -g b9r-relay -p '*' b9r-relay

COPY sshd_config /etc/ssh/sshd_config
COPY --chmod=755 upstream /usr/local/bin/b9r-git-upstream
ENTRYPOINT ["/usr/sbin/sshd", "-D", "-e"]
