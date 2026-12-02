#!/usr/bin/env bash
# Build (first time) and open a shell in the Session Kit container.
# Your Claude login and kit data live in Docker volumes, so they survive restarts.
set -euo pipefail
cd "$(dirname "$0")"
IMAGE=sessionkit
if [[ "${1:-}" == "--rebuild" ]] || ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    docker build -t "$IMAGE" .
fi
mkdir -p work
exec docker run -it --rm \
    --name sessionkit \
    -v sessionkit-claude:/home/kit/.claude \
    -v sessionkit-data:/home/kit/.sessionkit \
    -v sessionkit-config:/home/kit/.config \
    -v "$PWD/work":/home/kit/work \
    "$IMAGE"
