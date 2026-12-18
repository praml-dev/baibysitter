FROM debian:13-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends nginx-light socat \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -m 0700 -o 65534 -g 65534 /relay \
    && touch /relay/.keep \
    && printf '%s\n' \
        'pid /tmp/nginx.pid;' \
        'error_log stderr;' \
        'events {}' \
        'http {' \
        '  access_log off;' \
        '  client_body_temp_path /tmp/client;' \
        '  proxy_temp_path /tmp/proxy;' \
        '  fastcgi_temp_path /tmp/fastcgi;' \
        '  uwsgi_temp_path /tmp/uwsgi;' \
        '  scgi_temp_path /tmp/scgi;' \
        '  upstream llm { server unix:/relay/llm.sock; }' \
        '  server {' \
        '    listen 127.0.0.1:8317;' \
        '    client_max_body_size 32m;' \
        '    location = / { default_type text/plain; return 200 "Baibysitter LLM proxy API"; }' \
        '    location /v1/ {' \
        '      proxy_pass http://llm/v1/;' \
        '      proxy_http_version 1.1;' \
        '      proxy_buffering off;' \
        '      proxy_request_buffering off;' \
        '      proxy_read_timeout 600s;' \
        '    }' \
        '    location / { return 404; }' \
        '  }' \
        '}' >/etc/b9r-loopback.conf
