#!/bin/bash
# check.sh [BASE]: builds the runner image and packages the Linux sample app in
# it, as a job would. Registers nothing with GitHub.
set -euo pipefail

base="${1:-ubuntu:24.04}"
here="$(cd "$(dirname "$0")" && pwd)"
source_root="$(cd "$here/../.." && pwd)"
image="gp-runner:check-${base//[:\/]/-}"

docker build -t "$image" --build-arg "BASE=$base" "$here"

echo "== Refuses to start without a runner config"
status=0
docker run --rm -i --init "$image" </dev/null || status=$?
[ "$status" -eq 2 ] || { echo "Expected status 2, got $status" >&2; exit 1; }

echo "== Runner, display, sudo, and the sample AppImage"
docker run --rm -i --init --cpus 4 --memory 8g --pids-limit 4096 --shm-size 1g \
  -v "$source_root:/src:ro" "$image" bash -euo pipefail -c '
    [ "$(id -un)" = runner ]
    ./bin/Runner.Listener --version
    xwininfo -root | grep -q "Width: 1280"
    sudo -n apt-get update -qq
    cp -r /src /tmp/work && cd /tmp/work
    export GP_GNUSTEP_CLI_ROOT=/tmp/gnustep-cli-new GP_GNUSTEP_CLI_LOG_ROOT=/tmp/gnustep-cli-new-logs
    ./scripts/ci/gnustep-cli-new-bootstrap-smoke.sh
    export PATH="$GP_GNUSTEP_CLI_ROOT/bin:$GP_GNUSTEP_CLI_ROOT/Tools:$GP_GNUSTEP_CLI_ROOT/System/Tools:$PATH"
    pwsh -NoProfile -File scripts/run-packaging-pipeline.ps1 -Manifest examples/sample-linux/package.manifest.json -Backend appimage -RunSmoke
    ls -l examples/sample-linux/dist/packages/*.AppImage
  '
