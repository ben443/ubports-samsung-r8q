#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$(realpath -- "$0")")"

ADAPTATION_TOOLS_REPO="${ADAPTATION_TOOLS_REPO:-https://gitlab.com/ubports/porting/community-ports/halium-generic-adaptation-build-tools.git}"
ADAPTATION_TOOLS_BRANCH="${ADAPTATION_TOOLS_BRANCH:-main}"

if [ ! -d build ]; then
    git clone --depth 1 --branch "$ADAPTATION_TOOLS_BRANCH" \
        "$ADAPTATION_TOOLS_REPO" build
fi

if [ ! -x build/build.sh ]; then
    echo "Missing executable build/build.sh; check the adaptation build-tools checkout." >&2
    exit 1
fi

if [ "${1:-}" = "--fetch-tools-only" ]; then
    exit 0
fi

exec bash ./scripts/build-port.sh "$@"
