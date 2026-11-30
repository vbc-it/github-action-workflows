# check=skip=InvalidDefaultArgInFrom
# Caller fixtures on top of tests/container_image_base, built one target at a time
# by tests/secret_scan/test_secret_scan.sh with BASE set to the base image by digest.
# Only "clean" adds no token; the others add one the image scan must still find.
ARG BASE

# FAKE 1Password service account token, generated at build time.
FROM ${BASE} AS builder
RUN printf 'OP_SERVICE_ACCOUNT_TOKEN=ops_eyJ%s\n' "$(head -c 240 /dev/urandom | base64 | tr -d '\n')" \
    > /tmp/fake.env

FROM ${BASE} AS clean
COPY Dockerfile /Dockerfile

# fake.env exists only in the build context that the test writes.
FROM ${BASE} AS copy-context
COPY fake.env /etc/fake.env

FROM ${BASE} AS copy-from-builder
COPY --from=builder /tmp/fake.env /etc/fake.env

FROM builder AS from-builder
COPY Dockerfile /Dockerfile
