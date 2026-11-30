# Negative fixture for the image secret scan of container-image: test-self
# expects its build to fail. Pinned by digest like tests/container_image.
FROM busybox:1.37.0@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec

# FAKE 1Password service account token, not a credential: "ops_eyJ" and 320
# random base64 characters, the shape the betterleaks rule
# 1password-service-account-token matches. It is generated at build time, so
# no token-shaped string is committed to this repository.
RUN printf 'OP_SERVICE_ACCOUNT_TOKEN=ops_eyJ%s\n' "$(head -c 240 /dev/urandom | base64 | tr -d '\n')" \
    > /etc/fake-op-service-account-token.env
