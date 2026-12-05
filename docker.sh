#!/usr/bin/env bash
# Run a command in this directory inside an ifx container. Works on Apple
# Silicon through OrbStack / Docker Desktop (amd64 emulation).
#
#   ./docker.sh                       # ./check_codegen.sh with the newest ifx (built from apt)
#   ONEAPI=2026.1 ./docker.sh         # any oneAPI release in Intel's apt repo
#   IMAGE=intel/fortran-essentials:2025.1.3-0-devel-ubuntu24.04 ./docker.sh
#   ./docker.sh bash -c 'make && ./repro 1000000 1000 3'
set -euo pipefail
cd "$(dirname "$0")"
ONEAPI=${ONEAPI:-2026.2}
if [ -z "${IMAGE:-}" ]; then
    IMAGE=ifx:$ONEAPI
    docker image inspect "$IMAGE" >/dev/null 2>&1 ||
        docker build -q --platform linux/amd64 --build-arg ONEAPI="$ONEAPI" -t "$IMAGE" . >&2
fi
[ $# -gt 0 ] || set -- ./check_codegen.sh
exec docker run --rm --platform linux/amd64 -e OUT="codegen/${IMAGE##*:}" -v "$PWD":/w -w /w "$IMAGE" "$@"
