FROM debian:13

RUN apt-get update && apt-get install -y --no-install-recommends openssh-server \
    && rm -rf /var/lib/apt/lists/* /etc/ssh/ssh_host_*

COPY sshd_config /etc/ssh/sshd_config
COPY --chmod=755 upstream /usr/local/bin/b9r-git-upstream
COPY --chmod=755 entrypoint.sh /usr/local/bin/b9r-git-entrypoint
ENTRYPOINT ["/usr/local/bin/b9r-git-entrypoint"]
CMD ["/usr/sbin/sshd", "-D", "-e"]
