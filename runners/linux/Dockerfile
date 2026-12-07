# A one-job GitHub Actions runner for the reusable workflow's AppImage jobs.
# See docs/self-hosted-runners.md.
#
# BASE sets the glibc floor of the AppImages it builds: ubuntu:24.04 (the
# workflow's hosted default) or debian:trixie.
ARG BASE=ubuntu:24.04
FROM ${BASE}

ARG RUNNER_VERSION=2.338.2
ARG RUNNER_SHA256=baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40
ARG PWSH_VERSION=7.4.6
ARG PWSH_SHA256=6f6015203c47806c5cc444c19d8ed019695e610fbd948154264bf9ca8e157561

ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

# Build and AppImage tools, a private display for smoke launches, and sudo:
# the workflow installs each app's own apt packages with it.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      binutils build-essential ca-certificates curl dbus-x11 desktop-file-utils file \
      fonts-dejavu-core git gzip imagemagick jq make pkg-config procps python3 \
      squashfs-tools sudo tar unzip x11-utils xauth xvfb xz-utils zip zsync \
      "$(apt-cache search --names-only '^libicu[0-9]+$' | awk '{print $1}' | sort -V | tail -n 1)" \
 && rm -rf /var/lib/apt/lists/*

RUN curl -fsSLo /tmp/pwsh.tar.gz "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-x64.tar.gz" \
 && echo "${PWSH_SHA256}  /tmp/pwsh.tar.gz" | sha256sum -c - \
 && mkdir -p /opt/microsoft/powershell/7 \
 && tar -xzf /tmp/pwsh.tar.gz -C /opt/microsoft/powershell/7 \
 && chmod +x /opt/microsoft/powershell/7/pwsh \
 && ln -s /opt/microsoft/powershell/7/pwsh /usr/bin/pwsh \
 && rm /tmp/pwsh.tar.gz

RUN useradd --create-home --shell /bin/bash runner \
 && echo 'runner ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/runner \
 && curl -fsSLo /tmp/runner.tar.gz "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz" \
 && echo "${RUNNER_SHA256}  /tmp/runner.tar.gz" | sha256sum -c - \
 && mkdir /home/runner/actions-runner \
 && tar -xzf /tmp/runner.tar.gz -C /home/runner/actions-runner \
 && /home/runner/actions-runner/bin/installdependencies.sh \
 && chown -R runner:runner /home/runner \
 && rm -rf /tmp/runner.tar.gz /var/lib/apt/lists/*

COPY entrypoint.sh /usr/local/bin/runner-entrypoint
USER runner
WORKDIR /home/runner/actions-runner
ENTRYPOINT ["/usr/local/bin/runner-entrypoint"]
