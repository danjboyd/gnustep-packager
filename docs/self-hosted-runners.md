# Self-hosted runners

`runners/linux` runs AppImage jobs on your own x86-64 Linux machine, so they use
no GitHub-hosted minutes. Each job gets a new container, deleted afterwards.
Artifact storage still counts against the account.

## Before you start
- **Private repositories only.** On a public one, anyone's pull request could
  run code on your machine. `serve.sh` refuses public repositories.
- **A job is trusted code.** It's root inside its container and can reach
  whatever the container's network can, including your LAN. Restrict that with
  the host's firewall if it matters. The container gets no host folders and no
  Docker socket; don't add either.
- **Runners belong to one repository.** On a user account, GitHub has no
  account-wide runners, so run one `serve.sh` per repository.

The host needs Docker, `jq` and `gh`, logged in as an admin of the repository.

## Set up
1. Build the image. The base sets the oldest glibc your AppImages run on:
   ```
   docker build -t gp-runner:ubuntu-24.04 runners/linux
   docker build -t gp-runner:trixie --build-arg BASE=debian:trixie runners/linux
   ```
   `runners/linux/check.sh` builds it and packages the sample app in it, without
   registering anything.
2. Start serving a repository. It takes one job at a time until you stop it:
   ```
   runners/linux/serve.sh OWNER/REPO
   ```
   The optional second and third arguments are the image and the label
   (`gnustep-appimage`). Set `GP_RUNNER_CPUS` (4) and `GP_RUNNER_MEMORY` (8g) to
   change the limits.
3. Point the app's AppImage job at the label:
   ```yaml
   runs-on-appimage: '["self-hosted","linux","x64","gnustep-appimage"]'
   ```

Apps from the starter kit set the repository variable `KIT_RUNNER_LINUX` to that
same array instead. Remove it to go back to hosted runners.

With the machine off, jobs wait in GitHub's queue; they don't fall back to
hosted runners.

## Workflow inputs
- Leave `skip-default-host-setup` at `false`. `true` also skips the
  `toolchain-variant: patched` check.
- Leave `container-appimage` and `appimage-clean-smoke-image` unset: both need
  Docker inside the job. Run the clean-host smoke on a hosted runner.

## Updating
GitHub stops giving jobs to runners that are too old. Update `RUNNER_VERSION`
and `RUNNER_SHA256` in the Dockerfile from
[actions/runner releases](https://github.com/actions/runner/releases) and
rebuild every few weeks, which also picks up the distribution's security fixes
(add `--pull --no-cache`).

## Windows
There is no Windows recipe. MSI validation installs and removes the app on the
runner, so use a disposable VM that's reset after every job, never a machine
someone uses.
