FROM docker.io/library/squid:6.13
COPY squid.conf /etc/squid/squid.conf
EXPOSE 3128
ENTRYPOINT ["/usr/sbin/squid", "-N", "-f", "/etc/squid/squid.conf"]
