#!/usr/bin/env bash
# ==============================================================================
# EasyTier Installer Bootstrap (install.sh) v2.0.0
# Installs easytier-manager.sh and registers `et` / `ET` global CLI commands
# Supports automatic Chinese / English language detection and --lang override
# Repository: https://github.com/jimzeng99-cyber/easytier-installer
# License: MIT
# ==============================================================================

set -euo pipefail

REPO_OWNER="jimzeng99-cyber"
REPO_NAME="easytier-installer"
REPO_BRANCH="${REPO_BRANCH:-main}"
DEFAULT_MANAGER_URL="https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}/easytier-manager.sh"
API_FALLBACK_URL="https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/contents/easytier-manager.sh?ref=${REPO_BRANCH}"

ET_ROOT_PREFIX="${ET_ROOT_PREFIX:-}"
SBIN_DIR="${ET_SBIN_DIR:-${ET_ROOT_PREFIX}/usr/local/sbin}"
BIN_DIR="${ET_BIN_DIR:-${ET_ROOT_PREFIX}/usr/local/bin}"
TARGET_MANAGER="${SBIN_DIR}/easytier-manager.sh"

GH_PROXY="${GH_PROXY:-}"
MANAGER_URL="${MANAGER_URL:-}"
OPT_LANG="${ET_LANG:-}"
WITH_CORE=0
NO_MENU=0
TMP_RAW=""
TMP_CLEAN=""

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
  --with-core       Install latest official EasyTier binaries immediately
  --no-menu         Do not launch interactive menu after installation
  --proxy <URL>     GitHub download mirror prefix (e.g. https://ghfast.top)
  --lang <zh|en>    Set default UI language (default: auto-detect from system)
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
      --lang)
        [ "$#" -ge 2 ] || die "--lang requires zh or en"
        OPT_LANG="$2"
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

  log "Installing curl, unzip, and ca-certificates..."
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
    if ! curl -fsSL --connect-timeout 15 --retry 3 --retry-delay 1 "$url" -o "$dest"; then
      if [ -z "$MANAGER_URL" ] && [ -z "$GH_PROXY" ]; then
        log "Primary raw CDN failed; trying GitHub API raw fallback..."
        curl -fsSL --connect-timeout 15 --retry 2 -H "Accept: application/vnd.github.raw" "$API_FALLBACK_URL" -o "$dest"
      else
        return 1
      fi
    fi
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$dest" "$url"
  else
    die "Neither curl nor wget is available"
  fi
}

resolve_source_manager() {
  local out_file="$1"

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

persist_initial_settings() {
  if [ -z "$GH_PROXY" ] && [ -z "$OPT_LANG" ]; then
    return 0
  fi
  local conf_dir
  if [ "$OS_NAME" = "macos" ]; then
    conf_dir="${ET_CONF_DIR:-${ET_ROOT_PREFIX}/usr/local/etc/easytier}"
  else
    conf_dir="${ET_CONF_DIR:-${ET_ROOT_PREFIX}/etc/easytier}"
  fi
  mkdir -p "$conf_dir"
  local state_file="${conf_dir}/manager.env"
  local old_umask
  old_umask="$(umask)"
  umask 077
  if [ ! -f "$state_file" ]; then
    cat > "$state_file" <<EOF
# EasyTier Manager settings
GH_PROXY="${GH_PROXY%/}"
NODE_MODE="toml"
WEB_CONFIG_SERVER=""
WEB_NODE_HOSTNAME=""
UI_LANG="${OPT_LANG}"
EOF
  else
    if [ -n "$GH_PROXY" ]; then
      bash "$TARGET_MANAGER" proxy "${GH_PROXY%/}" >/dev/null
    fi
    if [ -n "$OPT_LANG" ]; then
      bash "$TARGET_MANAGER" lang "$OPT_LANG" >/dev/null
    fi
  fi
  umask "$old_umask"
  chmod 0600 "$state_file" 2>/dev/null || true
}

main() {
  parse_args "$@"
  require_root
  detect_os
  ensure_base_tools

  TMP_RAW="$(mktemp "${TMPDIR:-/tmp}/et-bootstrap-raw.XXXXXX")"
  TMP_CLEAN="$(mktemp "${TMPDIR:-/tmp}/et-bootstrap.XXXXXX")"
  trap 'rm -f "${TMP_RAW:-}" "${TMP_CLEAN:-}"' EXIT

  resolve_source_manager "$TMP_RAW"

  tr -d '\r' < "$TMP_RAW" > "$TMP_CLEAN"
  if [ ! -s "$TMP_CLEAN" ]; then
    die "Downloaded manager script is empty"
  fi
  if ! bash -n "$TMP_CLEAN" 2>/dev/null; then
    die "Manager script failed bash syntax check"
  fi

  mkdir -p "$SBIN_DIR" "$BIN_DIR"
  install -m 0755 "$TMP_CLEAN" "$TARGET_MANAGER"
  ln -sfn "$TARGET_MANAGER" "${BIN_DIR}/et"
  ln -sfn "$TARGET_MANAGER" "${BIN_DIR}/ET"

  persist_initial_settings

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
