# Base image fixture for the image secret scan of container-image: a third-party
# base image that ships an example token in its docs. tests/secret_scan/test_secret_scan.sh
# pushes it to a local registry and builds tests/container_image_on_base on it.
FROM busybox:1.37.0@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec

# FAKE 1Password service account token, generated at build time like the one in
# tests/container_image_leak, so no token-shaped string is committed.
RUN mkdir -p /usr/share/doc/example-app && \
    printf 'OP_SERVICE_ACCOUNT_TOKEN=ops_eyJ%s\n' "$(head -c 240 /dev/urandom | base64 | tr -d '\n')" \
    > /usr/share/doc/example-app/example.env
