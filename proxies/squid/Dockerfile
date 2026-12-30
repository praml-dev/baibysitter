# Operator-selected Canonical Ubuntu Squid image and tag.
FROM docker.io/ubuntu/squid:7.7-26.10_edge
COPY --chmod=0755 start.sh /usr/local/bin/b9r-squid
ENTRYPOINT ["/usr/local/bin/b9r-squid"]
