#!/usr/bin/env bash
# The podman driver's built-in create playbook pulls each pre-built image once,
# without retry, and quay.io's CDN sometimes drops a download. Molecule runs
# this as its `shell` dependency, before create, so the images are already local.
set -euo pipefail

attempts=3
delay=10

for image in "$@"; do
  if podman image exists "$image"; then
    echo "Image $image is present"
    continue
  fi
  for ((i = 1; ; i++)); do
    echo "Pulling $image (attempt $i/$attempts)"
    if podman pull --quiet "$image"; then
      break
    fi
    if ((i >= attempts)); then
      echo "Can't pull image $image after $attempts attempts" >&2
      exit 1
    fi
    echo "Pulling $image failed, retrying in $((delay * i))s" >&2
    sleep $((delay * i))
  done
done
