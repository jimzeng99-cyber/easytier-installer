#!/usr/bin/env bash
# ==============================================================================
# EasyTier Installer Bootstrap (install.sh)
# Installs easytier-manager.sh and registers `et` / `ET` global CLI commands
# Repository: https://github.com/jimzeng99-cyber/easytier-installer
# License: MIT
# ==============================================================================

set -euo pipefail

REPO_OWNER="jimzeng99-cyber"
REPO_NAME="easytier-installer"
REPO_BRANCH="${REPO_BRANCH:-main}"
DEFAULT_MANAGER_URL="https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}/easytier-manager.sh"

ET_ROOT_PREFIX="${ET_ROOT_PREFIX:-}"
SBIN_DIR="${ET_SBIN_DIR:-${ET_ROOT_PREFIX}/usr/local/sbin}"
BIN_DIR="${ET_BIN_DIR:-${ET_ROOT_PREFIX}/usr/local/bin}"
TARGET_MANAGER="${SBIN_DIR}/easytier-manager.sh"

GH_PROXY="${GH_PROXY:-}"
MANAGER_URL="${MANAGER_URL:-}"
WITH_CORE=0
NO_MENU=0

log() {
  printf '[easytier-installer] %s\n' "$*"
}

die() {
  printf '[easytier-installer] ERROR: %s\n' "$*" >&2
  exit 1
}

print_usage() {
  cat <<'EOF'
Usage:
  sudo bash install.sh [options]

Options:
  --with-core       Install latest official EasyTier binary immediately
  --no-menu         Do not launch interactive menu after installation
  --proxy <URL>     GitHub download mirror prefix (e.g. https://ghfast.top)
  -h, --help        Show this help message
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --with-core)
        WITH_CORE=1
        shift
        ;;
      --no-menu)
        NO_MENU=1
        shift
        ;;
      --proxy)
        [ "$#" -ge 2 ] || die "--proxy requires a URL argument"
        GH_PROXY="$2"
        shift 2
        ;;
      -h|--help)
        print_usage
        exit 0
        ;;
      *)
        die "Unknown argument: $1"
        ;;
    esac
  done
}

require_root() {
  if [ "${ET_SKIP_ROOT_CHECK:-0}" = "1" ]; then
    return 0
  fi
  if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    die "Please run as root (e.g. curl -fsSL ... | sudo bash)"
  fi
}

detect_os() {
  case "$(uname -s 2>/dev/null || echo unknown)" in
    Linux)  OS_NAME="linux" ;;
    Darwin) OS_NAME="macos" ;;
    *)      die "Unsupported operating system (only Linux and macOS are supported)" ;;
  esac
}

ensure_base_tools() {
  if command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1; then
    return 0
  fi

  [ "$OS_NAME" = "linux" ] || die "curl is required on macOS"

  log "Installing curl and ca-certificates..."
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl unzip ca-certificates
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache bash curl unzip ca-certificates
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q curl unzip ca-certificates
  elif command -v yum >/dev/null 2>&1; then
    yum install -y -q curl unzip ca-certificates
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm curl unzip ca-certificates
  else
    die "curl or wget is required; please install curl manually"
  fi
}

fetch_url() {
  local url="$1"
  local dest="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 15 --retry 2 "$url" -o "$dest"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$dest" "$url"
  else
    die "Neither curl nor wget is available"
  fi
}

resolve_source_manager() {
  local out_file="$1"

  # Prefer local easytier-manager.sh when running from a local repository clone
  local script_dir=""
  if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  fi

  if [ -z "$MANAGER_URL" ] && [ -n "$script_dir" ] && [ -f "${script_dir}/easytier-manager.sh" ]; then
    log "Installing easytier-manager.sh from local directory: ${script_dir}"
    cp "${script_dir}/easytier-manager.sh" "$out_file"
    return 0
  fi

  local effective_url="${MANAGER_URL:-$DEFAULT_MANAGER_URL}"
  if [ -z "$MANAGER_URL" ] && [ -n "$GH_PROXY" ]; then
    effective_url="${GH_PROXY%/}/${DEFAULT_MANAGER_URL}"
  fi

  log "Downloading easytier-manager.sh from: ${effective_url}"
  fetch_url "$effective_url" "$out_file"
}

persist_proxy_if_set() {
  [ -n "$GH_PROXY" ] || return 0
  local conf_dir
  if [ "$OS_NAME" = "macos" ]; then
    conf_dir="${ET_CONF_DIR:-${ET_ROOT_PREFIX}/usr/local/etc/easytier}"
  else
    conf_dir="${ET_CONF_DIR:-${ET_ROOT_PREFIX}/etc/easytier}"
  fi
  mkdir -p "$conf_dir"
  cat > "${conf_dir}/manager.env" <<EOF
# EasyTier Manager settings
GH_PROXY="${GH_PROXY%/}"
EOF
  chmod 0644 "${conf_dir}/manager.env"
}

main() {
  parse_args "$@"
  require_root
  detect_os
  ensure_base_tools

  local tmp_raw tmp_clean
  tmp_raw="$(mktemp "${TMPDIR:-/tmp}/et-bootstrap-raw.XXXXXX")"
  tmp_clean="$(mktemp "${TMPDIR:-/tmp}/et-bootstrap.XXXXXX")"
  trap 'rm -f "${tmp_raw:-}" "${tmp_clean:-}"' EXIT

  resolve_source_manager "$tmp_raw"

  tr -d '\r' < "$tmp_raw" > "$tmp_clean"
  if [ ! -s "$tmp_clean" ]; then
    die "Downloaded manager script is empty"
  fi
  if ! bash -n "$tmp_clean" 2>/dev/null; then
    die "Manager script failed bash syntax check"
  fi

  mkdir -p "$SBIN_DIR" "$BIN_DIR"
  install -m 0755 "$tmp_clean" "$TARGET_MANAGER"
  ln -sfn "$TARGET_MANAGER" "${BIN_DIR}/et"
  ln -sfn "$TARGET_MANAGER" "${BIN_DIR}/ET"

  persist_proxy_if_set

  log "Installed manager : ${TARGET_MANAGER}"
  log "Created shortcuts : ${BIN_DIR}/et , ${BIN_DIR}/ET"

  if [ "$WITH_CORE" -eq 1 ]; then
    log "Installing EasyTier official core binaries..."
    bash "$TARGET_MANAGER" install
  fi

  printf '\n'
  log "Installation complete! Run 'et' (or 'et help') at any time."

  if [ "$NO_MENU" -eq 0 ] && [ "${ET_SKIP_ROOT_CHECK:-0}" != "1" ] && [ -t 1 ] && [ -r /dev/tty ]; then
    exec bash "$TARGET_MANAGER" menu </dev/tty
  fi
}

main "$@"
