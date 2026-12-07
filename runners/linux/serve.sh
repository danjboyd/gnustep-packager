#!/bin/bash
# serve.sh OWNER/REPO [IMAGE] [LABEL]
#
# Keeps one single-job runner available to a private repository. Each job gets
# a fresh container that's deleted afterwards. Needs Docker, jq and a gh login
# with admin on the repository; that login stays outside the container.
set -euo pipefail

repo="${1:?usage: serve.sh OWNER/REPO [IMAGE] [LABEL]}"
image="${2:-gp-runner:ubuntu-24.04}"
label="${3:-gnustep-appimage}"
cpus="${GP_RUNNER_CPUS:-4}"
memory="${GP_RUNNER_MEMORY:-8g}"

# Anyone can open a pull request on a public repository, and its code would run
# here. Checked before every job, in case the repository is made public.
require_private() {
  [ "$(gh api "repos/$repo" --jq .private)" = "true" ] || {
    echo "Refusing: $repo isn't private, or can't be read." >&2
    exit 1
  }
}

docker image inspect "$image" >/dev/null
runner_id=""
container=""
cleanup() {
  [ -z "$container" ] || docker rm -f "$container" >/dev/null 2>&1 || true
  # Already gone if it ran a job; otherwise it would linger as offline.
  [ -z "$runner_id" ] || gh api -X DELETE "repos/$repo/actions/runners/$runner_id" >/dev/null 2>&1 || true
  runner_id=""
  container=""
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

while true; do
  require_private
  name="gp-$(hostname -s)-$(date +%s)-$RANDOM"
  response="$(jq -n --arg name "$name" --arg label "$label" \
    '{name: $name, runner_group_id: 1, labels: ["self-hosted", "linux", "x64", $label], work_folder: "_work"}' |
    gh api -X POST "repos/$repo/actions/runners/generate-jitconfig" --input -)"
  runner_id="$(jq -er .runner.id <<<"$response")"
  container="$name"
  echo "$(date +%FT%T) $name is waiting for a job from $repo"
  status=0
  jq -er .encoded_jit_config <<<"$response" |
    docker run --rm -i --init --name "$name" \
      --cpus "$cpus" --memory "$memory" --pids-limit 4096 --shm-size 1g \
      "$image" || status=$?
  unset response
  cleanup
  # Don't hammer GitHub when a runner can't start.
  [ "$status" -eq 0 ] || { echo "Runner exited with status $status; waiting a minute." >&2; sleep 60; }
done
