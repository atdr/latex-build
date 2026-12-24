#!/usr/bin/env bash
# Pulls the Docker image named by the argument, trying again when that fails:
# the full TeX Live image is a download of several GB, and Docker Hub or its
# CDN now and then drops one of its layers. PULL_ATTEMPTS and PULL_WAIT (the
# seconds before the second attempt, doubled for each later one) override
# the defaults, for testing.
set -euo pipefail

image=$1
attempts=${PULL_ATTEMPTS:-4}
wait=${PULL_WAIT:-10}

for ((attempt = 1; attempt <= attempts; attempt++)); do
  docker pull --quiet "$image" && exit 0
  [ "$attempt" -lt "$attempts" ] || break
  echo "::warning::Could not pull $image (attempt $attempt of $attempts);" \
    "trying again in $wait s"
  sleep "$wait"
  wait=$((wait * 2))
done
echo "::error::Could not pull $image in $attempts attempts"
exit 1
