#!/usr/bin/env bash
# ==============================================================================
# Backward-compatible shortcut installer entrypoint (install-et-shortcut.sh)
# Delegates to install.sh in jimzeng99-cyber/easytier-installer
# License: MIT
# ==============================================================================

set -euo pipefail

REPO_OWNER="jimzeng99-cyber"
REPO_NAME="easytier-installer"
REPO_BRANCH="${REPO_BRANCH:-main}"
INSTALLER_URL="${INSTALLER_URL:-https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}/install.sh}"
TMP_INSTALLER=""

main() {
  local script_dir=""
  if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  fi

  if [ -n "$script_dir" ] && [ -f "${script_dir}/install.sh" ]; then
    exec bash "${script_dir}/install.sh" --no-menu "$@"
  fi

  TMP_INSTALLER="$(mktemp "${TMPDIR:-/tmp}/et-shortcut-installer.XXXXXX")"
  trap 'rm -f "${TMP_INSTALLER:-}"' EXIT

  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 15 "$INSTALLER_URL" -o "$TMP_INSTALLER"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$TMP_INSTALLER" "$INSTALLER_URL"
  else
    printf '[install-et-shortcut] ERROR: curl or wget is required\n' >&2
    exit 1
  fi

  bash "$TMP_INSTALLER" --no-menu "$@"
}

main "$@"
