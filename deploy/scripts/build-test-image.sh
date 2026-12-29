#!/usr/bin/env bash
# build-test-image.sh <tag> <cache folder>: the server image for a test that throws it away again.
#
# libvips takes more than half of the build and changes only with the Dockerfile, so its layers come
# from the folder (kept by actions/cache, keyed by the Dockerfile). Never for an image that is
# published: there every layer is built fresh, `apk upgrade` above all.
# Needs a buildx builder that can export a cache (docker/setup-buildx-action).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

if [[ ! -f "$2/index.json" ]]; then
  docker buildx build --quiet --target libvips --cache-to "type=local,dest=$2,mode=max" server
fi
docker buildx build --quiet --load --cache-from "type=local,src=$2" --tag "$1" server
