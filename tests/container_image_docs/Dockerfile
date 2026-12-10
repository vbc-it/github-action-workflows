# Fixture for the built-in allowlist of the image secret scan of container-image:
# tests/secret_scan/test_secret_scan.sh expects its scan to pass. The files that
# packages install in every image hold example tokens there, and a configuration
# file holds a user:password@host URL, which the image scan does not report.
FROM busybox:1.37.0@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec

# FAKE 1Password service account tokens and a fake password, generated at build
# time like the one in tests/container_image_leak, so no token is committed.
RUN token() { printf 'OP_SERVICE_ACCOUNT_TOKEN=ops_eyJ%s\n' "$(head -c 240 /dev/urandom | base64 | tr -d '\n')"; } && \
    mkdir -p /usr/share/doc/example /usr/share/man/man1 /usr/local/lib/example/1.0/doc /etc/ssl/private /etc/example && \
    token > /usr/share/doc/example/README && \
    token > /usr/share/man/man1/example.1 && \
    token > /usr/local/lib/example/1.0/doc/README.md && \
    token > /etc/ssl/private/ssl-cert-snakeoil.key && \
    printf 'url = https://example:%s@db.example.invalid/example\n' "$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')" \
    > /etc/example/example.conf
