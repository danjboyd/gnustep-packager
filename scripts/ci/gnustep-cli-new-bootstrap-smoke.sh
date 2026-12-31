#!/bin/sh
set -eu

manifest_url="${GP_GNUSTEP_CLI_MANIFEST_URL:-https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.8/release-manifest.json}"
bootstrap_url="${GP_GNUSTEP_CLI_BOOTSTRAP_URL:-https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.8/gnustep-bootstrap.sh}"
# Digests of the default bootstrap scripts. Unset uses these; an empty value
# skips the check, for a caller testing an unpinned bootstrap URL.
bootstrap_sha256="${GP_GNUSTEP_CLI_BOOTSTRAP_SHA256-322470ad32170b534885063ec67d53c388518a5dc750e34380c2de172a81fa7f}"
bootstrap_ps1_sha256="${GP_GNUSTEP_CLI_BOOTSTRAP_PS1_SHA256-4bd3e6bf4e9e21688424a776bd35dd29d9bca2dd66697354d2ffaf7ef1769975}"
install_root="${GP_GNUSTEP_CLI_ROOT:-/tmp/gnustep-cli-new}"
log_root="${GP_GNUSTEP_CLI_LOG_ROOT:-/tmp/gnustep-cli-new-logs}"
smoke_root="${GP_GNUSTEP_CLI_SMOKE_ROOT:-/tmp/gnustep-cli-new-smoke}"
# "patched" also lays the release's patch layer (gnustep-cli-new v0.1.9 and
# later on Windows, v0.1.10 and later on Linux). Unset or "stock" doesn't.
toolchain_variant="${GP_TOOLCHAIN_VARIANT:-stock}"
case "$toolchain_variant" in
  stock|patched) ;;
  *)
    printf "GP_TOOLCHAIN_VARIANT must be 'stock' or 'patched', not '%s'\n" "$toolchain_variant" >&2
    exit 2
    ;;
esac

# The POSIX bootstrap only handles Linux and OpenBSD hosts. On MSYS2 the
# Windows artifacts are installed by the PowerShell bootstrap instead.
case "$(uname -s 2>/dev/null | tr '[:upper:]' '[:lower:]')" in
  mingw*|msys*|clang*|ucrt*|cygwin*) windows_host=1 ;;
  *) windows_host=0 ;;
esac
if [ "$windows_host" -eq 1 ]; then
  bootstrap_url=$(printf '%s\n' "$bootstrap_url" | sed 's/gnustep-bootstrap\.sh$/gnustep-bootstrap.ps1/')
  bootstrap_sha256="$bootstrap_ps1_sha256"
fi

mkdir -p "$install_root" "$log_root" "$smoke_root"
bootstrap_path="$smoke_root/$(basename "$bootstrap_url")"
report_path="$log_root/gnustep-cli-new-blocker-report.md"
host_context_path="$log_root/gnustep-cli-new-host-context.log"
path_context_path="$log_root/gnustep-cli-new-path-context.log"

run_logged() {
  log_path="$1"
  shift
  {
    printf '$'
    for arg in "$@"; do
      printf ' %s' "$arg"
    done
    printf '\n'
  } >"$log_path"
  status_code=0
  "$@" >>"$log_path" 2>&1 || status_code="$?"
  cat "$log_path"
  if [ "$status_code" -ne 0 ]; then
    printf 'command failed with exit code %s (log: %s)\n' "$status_code" "$log_path" >&2
  fi
  return "$status_code"
}

write_host_context() {
  {
    printf 'timestamp=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date)"
    printf 'uname=%s\n' "$(uname -a 2>/dev/null || printf unknown)"
    printf 'pwd=%s\n' "$(pwd)"
    printf 'shell=%s\n' "${SHELL:-unknown}"
    printf 'msystem=%s\n' "${MSYSTEM:-}"
    printf 'msys2_location=%s\n' "${MSYS2_LOCATION:-}"
    printf 'runner_os=%s\n' "${RUNNER_OS:-}"
    printf 'host_kind=%s\n' "${GP_GNUSTEP_CLI_HOST_KIND:-}"
    printf 'github_workflow=%s\n' "${GITHUB_WORKFLOW:-}"
    printf 'github_run_id=%s\n' "${GITHUB_RUN_ID:-}"
    printf 'github_ref=%s\n' "${GITHUB_REF:-}"
    printf 'install_root_posix=%s\n' "$install_root"
    printf 'log_root_posix=%s\n' "$log_root"
    printf 'smoke_root_posix=%s\n' "$smoke_root"
    if command -v cygpath >/dev/null 2>&1; then
      printf 'install_root_windows=%s\n' "$(cygpath -w "$install_root" 2>/dev/null || true)"
      printf 'log_root_windows=%s\n' "$(cygpath -w "$log_root" 2>/dev/null || true)"
      printf 'smoke_root_windows=%s\n' "$(cygpath -w "$smoke_root" 2>/dev/null || true)"
    fi
    printf '\nPATH entries:\n'
    printf '%s\n' "$PATH" | tr ':' '\n'
  } >"$host_context_path"
}

write_path_context() {
  {
    printf 'timestamp=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date)"
    printf 'PATH entries:\n'
    printf '%s\n' "$PATH" | tr ':' '\n'
    printf '\ncommand lookup:\n'
    for tool in gnustep curl tar gzip sh bash make clang cc powershell pwsh; do
      if command -v "$tool" >/dev/null 2>&1; then
        printf '%s=%s\n' "$tool" "$(command -v "$tool")"
      else
        printf '%s=\n' "$tool"
      fi
    done
    if command -v cygpath >/dev/null 2>&1; then
      printf '\ncygpath install roots:\n'
      cygpath -w "$install_root" 2>/dev/null || true
      cygpath -w "$install_root/bin" 2>/dev/null || true
      cygpath -w "$install_root/Tools" 2>/dev/null || true
      cygpath -w "$install_root/System/Tools" 2>/dev/null || true
    fi
    if command -v cmd.exe >/dev/null 2>&1; then
      printf '\ncmd.exe where gnustep:\n'
      cmd.exe /c where gnustep 2>/dev/null || true
    fi
  } >"$path_context_path"
}

write_report() {
  status="$1"
  {
    printf '# gnustep-cli-new Bootstrap Report\n\n'
    printf '%s\n' "- status: $status"
    printf '%s\n' "- host: $(uname -a 2>/dev/null || printf unknown)"
    printf '%s\n' "- manifest: $manifest_url"
    printf '%s\n' "- bootstrap: $bootstrap_url"
    printf '%s\n' "- install root: $install_root"
    printf '%s\n' "- host kind: ${GP_GNUSTEP_CLI_HOST_KIND:-unknown}"
    printf '%s\n\n' "- log root: $log_root"
    printf '## Command Contract\n\n'
    printf '```sh\n'
    printf '%s --json --yes setup --user --root "%s" --manifest "%s"%s\n' "$(basename "$bootstrap_url")" "$install_root" "$manifest_url" "$(if [ "$toolchain_variant" = "patched" ]; then printf ' --variant patched'; fi)"
    printf 'gnustep --version\n'
    printf 'gnustep doctor --json --manifest "%s"\n' "$manifest_url"
    printf 'gnustep new cli-tool HelloPackager --json\n'
    printf 'gnustep build --json\n'
    printf 'gnustep run --json\n'
    printf '```\n\n'
    for log_name in \
      gnustep-cli-new-host-context.log \
      gnustep-cli-new-path-context.log \
      gnustep-cli-new-selection.log \
      gnustep-cli-new-bootstrap-download.log \
      gnustep-cli-new-setup.log \
      gnustep-cli-new-version.log \
      gnustep-cli-new-doctor.json \
      gnustep-cli-new-new.json \
      gnustep-cli-new-build.json \
      gnustep-cli-new-run.json
    do
      log_path="$log_root/$log_name"
      if [ -f "$log_path" ]; then
        printf '## %s\n\n' "$log_name"
        printf '```text\n'
        tail -n 120 "$log_path"
        printf '\n```\n\n'
      fi
    done
  } >"$report_path"
}

finish_report() {
  status_code="$?"
  if [ "$status_code" -eq 0 ]; then
    write_report "passed"
  else
    write_report "failed"
  fi
  exit "$status_code"
}

trap finish_report EXIT

write_host_context

printf 'gnustep-cli-new manifest: %s\n' "$manifest_url" | tee "$log_root/gnustep-cli-new-selection.log"
printf 'gnustep-cli-new bootstrap: %s\n' "$bootstrap_url" | tee -a "$log_root/gnustep-cli-new-selection.log"
printf 'gnustep-cli-new root: %s\n' "$install_root" | tee -a "$log_root/gnustep-cli-new-selection.log"

run_logged "$log_root/gnustep-cli-new-bootstrap-download.log" \
  curl -fsSL --connect-timeout 30 --speed-limit 1 --speed-time 60 --retry 2 "$bootstrap_url" -o "$bootstrap_path"

if [ -n "$bootstrap_sha256" ]; then
  if command -v sha256sum >/dev/null 2>&1; then
    actual_sha256=$(sha256sum "$bootstrap_path" | cut -d ' ' -f 1)
  else
    actual_sha256=$(sha256 -q "$bootstrap_path")
  fi
  expected_sha256=$(printf '%s' "$bootstrap_sha256" | tr '[:upper:]' '[:lower:]')
  printf '%s sha256: %s (expected %s)\n' "$(basename "$bootstrap_path")" "$actual_sha256" "$expected_sha256" \
    | tee -a "$log_root/gnustep-cli-new-bootstrap-download.log"
  if [ "$actual_sha256" != "$expected_sha256" ]; then
    printf '%s sha256 mismatch: set the bootstrap digest for %s, or an empty one to skip the check\n' \
      "$(basename "$bootstrap_path")" "$bootstrap_url" >&2
    exit 1
  fi
fi

variant_args=""
if [ "$toolchain_variant" = "patched" ]; then
  variant_args="--variant patched"
fi
printf 'gnustep-cli-new toolchain variant: %s\n' "$toolchain_variant" | tee -a "$log_root/gnustep-cli-new-selection.log"

if [ "$windows_host" -eq 1 ]; then
  # The MSYS2 shell's minimal PATH usually omits PowerShell 7.
  pwsh_cmd=""
  for candidate in pwsh "/c/Program Files/PowerShell/7/pwsh.exe" powershell.exe; do
    if command -v "$candidate" >/dev/null 2>&1; then
      pwsh_cmd="$candidate"
      break
    fi
  done
  if [ -z "$pwsh_cmd" ]; then
    printf 'no PowerShell found for gnustep-bootstrap.ps1\n' | tee "$log_root/gnustep-cli-new-setup.log" >&2
    exit 1
  fi
  run_logged "$log_root/gnustep-cli-new-setup.log" \
    "$pwsh_cmd" -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$bootstrap_path")" \
    --json --yes setup --user --root "$(cygpath -w "$install_root")" \
    --manifest "$manifest_url" $variant_args
  # Keep the managed root's private usr/bin out of this shell: a second MSYS2
  # runtime ahead of ours replaces cat, tail and friends mid-script.
  PATH="$install_root/bin:$install_root/Tools:$install_root/System/Tools:$PATH"
else
  chmod +x "$bootstrap_path"
  run_logged "$log_root/gnustep-cli-new-setup.log" \
    "$bootstrap_path" --json --yes setup --user --root "$install_root" \
    --manifest "$manifest_url" $variant_args
  PATH="$install_root/bin:$install_root/Tools:$install_root/System/Tools:$PATH"
fi
export PATH

write_path_context

run_logged "$log_root/gnustep-cli-new-version.log" gnustep --version
run_logged "$log_root/gnustep-cli-new-doctor.json" gnustep doctor --json --manifest "$manifest_url"

work_root="$smoke_root/work"
rm -rf "$work_root"
mkdir -p "$work_root"
cd "$work_root"

run_logged "$log_root/gnustep-cli-new-new.json" gnustep new cli-tool HelloPackager --json
cd HelloPackager
run_logged "$log_root/gnustep-cli-new-build.json" gnustep build --json
if [ "$windows_host" -eq 1 ]; then
  # Match the MSI workflow: run the built executable directly on Windows.
  hello_exe="$(pwd)/obj/HelloPackager.exe"
  if [ ! -f "$hello_exe" ]; then
    printf 'expected Windows smoke executable was not produced: %s\n' "$hello_exe" | tee "$log_root/gnustep-cli-new-run.json" >&2
    exit 1
  fi
  run_logged "$log_root/gnustep-cli-new-run.json" "$hello_exe"
else
  run_logged "$log_root/gnustep-cli-new-run.json" gnustep run --json
fi
