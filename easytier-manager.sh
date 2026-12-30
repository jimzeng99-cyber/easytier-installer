#!/usr/bin/env bash
# ==============================================================================
# EasyTier Manager (et) v2.3.0
# Clean-room cross-platform installer, multi-tunnel configurator, and ET-Web
# fleet manager for EasyTier (Bilingual: Auto-detected Chinese / English)
# Platforms: Linux (systemd, Alpine OpenRC) and macOS (launchd)
# Repository: https://github.com/jimzeng99-cyber/easytier-installer
# License: MIT
# ==============================================================================

set -euo pipefail

MANAGER_VERSION="2.3.0"
REPO_OWNER="jimzeng99-cyber"
REPO_NAME="easytier-installer"
REPO_BRANCH="main"
MANAGER_RAW_URL="https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}/easytier-manager.sh"

UPSTREAM_REPO="EasyTier/EasyTier"
DEFAULT_PUBLIC_PEER="tcp://public.easytier.top:11010"
LAUNCHD_CORE_LABEL="io.easytier.core"
LAUNCHD_WEB_LABEL="io.easytier.web"
LAUNCHD_SOCKS5_LABEL="io.easytier.socks5"

# Allow root prefix override for isolated sandbox testing
ET_ROOT_PREFIX="${ET_ROOT_PREFIX:-}"

detect_os_raw() {
  case "$(uname -s 2>/dev/null || echo unknown)" in
    Linux)  printf 'linux' ;;
    Darwin) printf 'macos' ;;
    *)      printf 'unknown' ;;
  esac
}

OS_TYPE="${ET_OS_OVERRIDE:-$(detect_os_raw)}"

if [ "$OS_TYPE" = "macos" ]; then
  DEFAULT_CONF_DIR="${ET_ROOT_PREFIX}/usr/local/etc/easytier"
else
  DEFAULT_CONF_DIR="${ET_ROOT_PREFIX}/etc/easytier"
fi

INSTALL_DIR="${ET_INSTALL_DIR:-${ET_ROOT_PREFIX}/opt/easytier}"
BIN_DIR="${ET_BIN_DIR:-${ET_ROOT_PREFIX}/usr/local/bin}"
SBIN_DIR="${ET_SBIN_DIR:-${ET_ROOT_PREFIX}/usr/local/sbin}"
CONF_DIR="${ET_CONF_DIR:-${DEFAULT_CONF_DIR}}"
LOG_DIR="${ET_LOG_DIR:-${ET_ROOT_PREFIX}/var/log/easytier}"
NODE_STATE_DIR="${CONF_DIR}/state"

CONFIG_FILE="${CONF_DIR}/config.toml"
STATE_FILE="${CONF_DIR}/manager.env"
WEB_ENV_FILE="${CONF_DIR}/web.env"
WEB_DB_FILE="${CONF_DIR}/et-web.db"
SOCKS5_ENV_FILE="${CONF_DIR}/socks5.env"
SOCKS5_JSON_FILE="${CONF_DIR}/socks5.json"

CORE_BIN="${INSTALL_DIR}/bin/easytier-core"
CLI_BIN="${INSTALL_DIR}/bin/easytier-cli"
WEB_EMBED_BIN="${INSTALL_DIR}/bin/easytier-web-embed"
MANAGER_INSTALL_PATH="${SBIN_DIR}/easytier-manager.sh"

SYSTEMD_CORE_UNIT="${ET_ROOT_PREFIX}/etc/systemd/system/easytier.service"
OPENRC_CORE_INIT="${ET_ROOT_PREFIX}/etc/init.d/easytier"
LAUNCHD_CORE_PLIST="${ET_ROOT_PREFIX}/Library/LaunchDaemons/${LAUNCHD_CORE_LABEL}.plist"

SYSTEMD_WEB_UNIT="${ET_ROOT_PREFIX}/etc/systemd/system/easytier-web.service"
OPENRC_WEB_INIT="${ET_ROOT_PREFIX}/etc/init.d/easytier-web"
LAUNCHD_WEB_PLIST="${ET_ROOT_PREFIX}/Library/LaunchDaemons/${LAUNCHD_WEB_LABEL}.plist"

SYSTEMD_SOCKS5_UNIT="${ET_ROOT_PREFIX}/etc/systemd/system/et-socks5.service"
OPENRC_SOCKS5_INIT="${ET_ROOT_PREFIX}/etc/init.d/et-socks5"
LAUNCHD_SOCKS5_PLIST="${ET_ROOT_PREFIX}/Library/LaunchDaemons/${LAUNCHD_SOCKS5_LABEL}.plist"

# Terminal colors (disabled when stdout is not a TTY or NO_COLOR is set)
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_RED=$'\033[31m'
  C_CYAN=$'\033[36m'
else
  C_RESET=""
  C_BOLD=""
  C_DIM=""
  C_GREEN=""
  C_YELLOW=""
  C_RED=""
  C_CYAN=""
fi

# ------------------------------------------------------------------------------
# Persistent State & Bilingual Localization (zh / en)
# ------------------------------------------------------------------------------

GH_PROXY="${GH_PROXY:-}"
NODE_MODE="toml"
WEB_CONFIG_SERVER=""
WEB_NODE_HOSTNAME=""
SAVED_UI_LANG=""
UI_LANG="en"

WEB_API_PORT="11211"
WEB_CFG_PORT="22020"
WEB_CFG_PROTO="udp"
WEB_PUBLIC_HOST=""
WEB_DISABLE_REG="false"

SOCKS5_BIND_IP=""
SOCKS5_TS_IP=""
SOCKS5_PORT="7890"
SOCKS5_ENGINE=""

detect_system_lang() {
  if [ -n "${ET_LANG:-}" ]; then
    local env_l
    env_l="$(printf '%s' "$ET_LANG" | tr '[:upper:]' '[:lower:]')"
    case "$env_l" in
      zh*) printf 'zh'; return 0 ;;
      en*) printf 'en'; return 0 ;;
    esac
  fi

  local locale_str="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
  locale_str="$(printf '%s' "$locale_str" | tr '[:upper:]' '[:lower:]')"
  case "$locale_str" in
    zh*)
      printf 'zh'
      return 0
      ;;
  esac

  if [ "$OS_TYPE" = "macos" ] && [ -z "$locale_str" ] && command -v defaults >/dev/null 2>&1; then
    local mac_langs
    mac_langs="$(defaults read -g AppleLanguages 2>/dev/null | head -n 3 | tr '[:upper:]' '[:lower:]' || true)"
    case "$mac_langs" in
      *zh*)
        printf 'zh'
        return 0
        ;;
    esac
  fi

  printf 'en'
}

refresh_ui_lang() {
  if [ -n "${ET_LANG:-}" ]; then
    UI_LANG="$(detect_system_lang)"
  elif [ "$SAVED_UI_LANG" = "zh" ] || [ "$SAVED_UI_LANG" = "en" ]; then
    UI_LANG="$SAVED_UI_LANG"
  else
    UI_LANG="$(detect_system_lang)"
  fi
}

msg() {
  if [ "$UI_LANG" = "zh" ]; then
    printf '%s' "$1"
  else
    printf '%s' "$2"
  fi
}

load_state() {
  if [ -r "$STATE_FILE" ]; then
    local line key val
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        ''|\#*) continue ;;
        *=*)
          key="${line%%=*}"
          val="${line#*=}"
          val="${val#\"}"
          val="${val%\"}"
          case "$key" in
            GH_PROXY)
              if [ -z "${GH_PROXY:-}" ]; then
                GH_PROXY="$val"
              fi
              ;;
            NODE_MODE)         NODE_MODE="$val" ;;
            WEB_CONFIG_SERVER) WEB_CONFIG_SERVER="$val" ;;
            WEB_NODE_HOSTNAME) WEB_NODE_HOSTNAME="$val" ;;
            UI_LANG)           SAVED_UI_LANG="$val" ;;
          esac
          ;;
      esac
    done < "$STATE_FILE"
  fi
  refresh_ui_lang
}

save_state() {
  mkdir -p "$CONF_DIR"
  local clean_proxy="${GH_PROXY%/}"
  local old_umask
  old_umask="$(umask)"
  umask 077
  cat > "$STATE_FILE" <<EOF
# EasyTier Manager settings
GH_PROXY="${clean_proxy}"
NODE_MODE="${NODE_MODE}"
WEB_CONFIG_SERVER="${WEB_CONFIG_SERVER}"
WEB_NODE_HOSTNAME="${WEB_NODE_HOSTNAME}"
UI_LANG="${SAVED_UI_LANG}"
EOF
  umask "$old_umask"
  chmod 0600 "$STATE_FILE"
}

load_web_state() {
  if [ -r "$WEB_ENV_FILE" ]; then
    local line key val
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        ''|\#*) continue ;;
        *=*)
          key="${line%%=*}"
          val="${line#*=}"
          val="${val#\"}"
          val="${val%\"}"
          case "$key" in
            WEB_API_PORT)    WEB_API_PORT="$val" ;;
            WEB_CFG_PORT)    WEB_CFG_PORT="$val" ;;
            WEB_CFG_PROTO)   WEB_CFG_PROTO="$val" ;;
            WEB_PUBLIC_HOST) WEB_PUBLIC_HOST="$val" ;;
            WEB_DISABLE_REG) WEB_DISABLE_REG="$val" ;;
          esac
          ;;
      esac
    done < "$WEB_ENV_FILE"
  fi
}

save_web_state() {
  mkdir -p "$CONF_DIR"
  local old_umask
  old_umask="$(umask)"
  umask 077
  cat > "$WEB_ENV_FILE" <<EOF
# EasyTier Self-Hosted Web Console settings
WEB_API_PORT="${WEB_API_PORT}"
WEB_CFG_PORT="${WEB_CFG_PORT}"
WEB_CFG_PROTO="${WEB_CFG_PROTO}"
WEB_PUBLIC_HOST="${WEB_PUBLIC_HOST}"
WEB_DISABLE_REG="${WEB_DISABLE_REG}"
EOF
  umask "$old_umask"
  chmod 0600 "$WEB_ENV_FILE"
}

load_socks5_state() {
  if [ -r "$SOCKS5_ENV_FILE" ]; then
    local line key val
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        ''|\#*) continue ;;
        *=*)
          key="${line%%=*}"
          val="${line#*=}"
          val="${val#\"}"
          val="${val%\"}"
          case "$key" in
            SOCKS5_BIND_IP) SOCKS5_BIND_IP="$val" ;;
            SOCKS5_TS_IP)   SOCKS5_TS_IP="$val" ;;
            SOCKS5_PORT)    SOCKS5_PORT="$val" ;;
            SOCKS5_ENGINE)  SOCKS5_ENGINE="$val" ;;
          esac
          ;;
      esac
    done < "$SOCKS5_ENV_FILE"
  fi
}

save_socks5_state() {
  mkdir -p "$CONF_DIR"
  local old_umask
  old_umask="$(umask)"
  umask 077
  cat > "$SOCKS5_ENV_FILE" <<EOF
# EasyTier + Tailscale Mesh-Only Dual-Stack Proxy settings
SOCKS5_BIND_IP="${SOCKS5_BIND_IP}"
SOCKS5_TS_IP="${SOCKS5_TS_IP}"
SOCKS5_PORT="${SOCKS5_PORT}"
SOCKS5_ENGINE="${SOCKS5_ENGINE}"
EOF
  umask "$old_umask"
  chmod 0600 "$SOCKS5_ENV_FILE"
}

# Initialize language immediately on startup
load_state

# ------------------------------------------------------------------------------
# Logging & Interactive Prompt Helpers
# ------------------------------------------------------------------------------

info() {
  printf '%s[INFO]%s %s\n' "$C_CYAN" "$C_RESET" "$*"
}

ok() {
  printf '%s[ OK ]%s %s\n' "$C_GREEN" "$C_RESET" "$*"
}

warn() {
  printf '%s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2
}

err() {
  printf '%s[ERR ]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2
}

die() {
  err "$*"
  exit 1
}

prompt_line() {
  local prompt_text="$1"
  local default_val="${2:-}"
  local reply=""

  if [ -n "$default_val" ]; then
    printf '%s [%s]: ' "$prompt_text" "$default_val" >&2
  else
    printf '%s: ' "$prompt_text" >&2
  fi

  if [ -t 0 ]; then
    IFS= read -r reply || true
  elif [ -r /dev/tty ]; then
    IFS= read -r reply </dev/tty || true
  fi

  if [ -z "$reply" ]; then
    printf '%s' "$default_val"
  else
    printf '%s' "$reply"
  fi
}

prompt_secret() {
  local prompt_text="$1"
  local default_val="${2:-}"
  local reply=""

  if [ -n "$default_val" ]; then
    printf '%s [%s]: ' "$prompt_text" "$(msg "留空保持现有密钥" "Enter to keep current")" >&2
  else
    printf '%s: ' "$prompt_text" >&2
  fi

  if [ -t 0 ]; then
    IFS= read -r -s reply || true
    printf '\n' >&2
  elif [ -r /dev/tty ]; then
    IFS= read -r -s reply </dev/tty || true
    printf '\n' >&2
  fi

  if [ -z "$reply" ]; then
    printf '%s' "$default_val"
  else
    printf '%s' "$reply"
  fi
}

prompt_yes_no() {
  local prompt_text="$1"
  local default_ans="${2:-y}"
  local hint="Y/n"
  local ans=""

  if [ "$default_ans" = "n" ]; then
    hint="y/N"
  fi

  printf '%s (%s): ' "$prompt_text" "$hint" >&2
  if [ -t 0 ]; then
    IFS= read -r ans || true
  elif [ -r /dev/tty ]; then
    IFS= read -r ans </dev/tty || true
  fi

  ans="$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]')"
  if [ -z "$ans" ]; then
    ans="$default_ans"
  fi

  case "$ans" in
    y|yes) return 0 ;;
    *)     return 1 ;;
  esac
}

pause_enter() {
  printf '\n%s' "$(msg "按回车键返回菜单..." "Press Enter to return to menu...")" >&2
  if [ -t 0 ]; then
    IFS= read -r _ || true
  elif [ -r /dev/tty ]; then
    IFS= read -r _ </dev/tty || true
  fi
}

ensure_root() {
  if [ "${ET_SKIP_ROOT_CHECK:-0}" = "1" ]; then
    return 0
  fi
  if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1 && { [ -t 0 ] || [ -r /dev/tty ]; }; then
      info "$(msg "需要管理员权限，正在通过 sudo 重新执行..." "Root privileges required; re-running via sudo...")"
      exec sudo -E bash "$0" "$@"
    fi
    die "$(msg "请使用 root 权限运行，例如" "Please run as root, e.g."): sudo et $*"
  fi
}

build_download_url() {
  local raw_url="$1"
  local proxy="${GH_PROXY%/}"
  if [ -n "$proxy" ]; then
    printf '%s/%s' "$proxy" "$raw_url"
  else
    printf '%s' "$raw_url"
  fi
}

# ------------------------------------------------------------------------------
# Platform, Architecture & Init System Detection
# ------------------------------------------------------------------------------

detect_arch() {
  local raw_arch="${ET_ARCH_OVERRIDE:-$(uname -m 2>/dev/null || echo unknown)}"
  case "$OS_TYPE" in
    macos)
      case "$raw_arch" in
        arm64|aarch64) printf 'aarch64' ;;
        x86_64|amd64)  printf 'x86_64' ;;
        *) die "$(msg "不支持的 macOS 架构" "Unsupported macOS architecture"): $raw_arch" ;;
      esac
      ;;
    linux)
      case "$raw_arch" in
        x86_64|amd64)   printf 'x86_64' ;;
        aarch64|arm64)  printf 'aarch64' ;;
        armv7l|armv7)
          if [ -e /lib/ld-linux-armhf.so.3 ] || [ -e /usr/lib/arm-linux-gnueabihf ]; then
            printf 'armv7hf'
          else
            printf 'armv7'
          fi
          ;;
        armv6l|arm)
          if [ -e /lib/ld-linux-armhf.so.3 ]; then
            printf 'armhf'
          else
            printf 'arm'
          fi
          ;;
        mips)           printf 'mips' ;;
        mipsel)         printf 'mipsel' ;;
        riscv64)        printf 'riscv64' ;;
        loongarch64)    printf 'loongarch64' ;;
        ppc64le)        printf 'ppc64le' ;;
        *) die "$(msg "不支持的 Linux 架构" "Unsupported Linux architecture"): $raw_arch" ;;
      esac
      ;;
    *)
      die "$(msg "不支持的操作系统（仅支持 Linux 与 macOS）" "Unsupported OS (only Linux and macOS are supported)"): $OS_TYPE"
      ;;
  esac
}

resolve_asset_name() {
  local version="$1"
  local arch
  arch="$(detect_arch)"
  printf 'easytier-%s-%s-%s.zip' "$OS_TYPE" "$arch" "$version"
}

detect_init_system() {
  if [ -n "${ET_INIT_OVERRIDE:-}" ]; then
    printf '%s' "$ET_INIT_OVERRIDE"
    return 0
  fi

  if [ "$OS_TYPE" = "macos" ]; then
    printf 'launchd'
    return 0
  fi

  if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
    printf 'systemd'
    return 0
  fi

  if [ -f /etc/alpine-release ] || command -v rc-service >/dev/null 2>&1; then
    printf 'openrc'
    return 0
  fi

  if command -v systemctl >/dev/null 2>&1; then
    printf 'systemd'
    return 0
  fi

  printf 'none'
}

# ------------------------------------------------------------------------------
# Dependencies, Networking & Checksum Verification
# ------------------------------------------------------------------------------

ensure_dependencies() {
  local missing=()
  command -v curl >/dev/null 2>&1 || missing+=("curl")
  command -v unzip >/dev/null 2>&1 || missing+=("unzip")

  if [ "${#missing[@]}" -eq 0 ]; then
    return 0
  fi

  info "$(msg "正在安装缺失的基础依赖" "Installing missing base packages"): ${missing[*]}"
  if [ "$OS_TYPE" = "macos" ]; then
    die "$(msg "缺少依赖工具，请先安装 Xcode Command Line Tools" "Missing required tools; please install Xcode Command Line Tools"): ${missing[*]}"
  fi

  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}" ca-certificates
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache "${missing[@]}" ca-certificates
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q "${missing[@]}" ca-certificates
  elif command -v yum >/dev/null 2>&1; then
    yum install -y -q "${missing[@]}" ca-certificates
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm "${missing[@]}" ca-certificates
  else
    die "$(msg "无法自动安装依赖，请手动安装后重试" "Cannot auto-install packages; please install manually"): ${missing[*]}"
  fi
}

http_get_file() {
  local url="$1"
  local dest="$2"
  curl -fL --connect-timeout 15 --retry 3 --retry-delay 1 -sS "$url" -o "$dest"
}

fetch_latest_version() {
  local tag=""
  local api_url="https://api.github.com/repos/${UPSTREAM_REPO}/releases/latest"

  tag="$(curl -fsSL --connect-timeout 10 "$api_url" 2>/dev/null \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    | head -n 1 || true)"

  if [ -z "$tag" ]; then
    local latest_url effective_url
    latest_url="$(build_download_url "https://github.com/${UPSTREAM_REPO}/releases/latest")"
    effective_url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' --connect-timeout 10 "$latest_url" 2>/dev/null || true)"
    case "$effective_url" in
      */releases/tag/*)
        tag="${effective_url##*/releases/tag/}"
        tag="${tag%%\?*}"
        tag="${tag%/}"
        ;;
    esac
  fi

  [ -n "$tag" ] || die "$(msg "无法获取 EasyTier 最新版本号，请检查网络或配置代理 (et proxy)" "Failed to fetch latest EasyTier version; check network or set mirror via 'et proxy'")"
  printf '%s' "$tag"
}

compute_sha256() {
  local file_path="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file_path" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file_path" | awk '{print $1}'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 "$file_path" | awk '{print $NF}'
  else
    die "$(msg "未找到 sha256sum / shasum / openssl，无法校验完整性" "No SHA-256 tool found (sha256sum/shasum/openssl)")"
  fi
}

verify_asset_checksum() {
  local archive_file="$1"
  local asset_name="$2"
  local sums_file="$3"

  local expected
  expected="$(awk -v target="$asset_name" '
    NF >= 2 {
      fname = $2
      sub(/^\*/, "", fname)
      if (fname == target) {
        print tolower($1)
        exit
      }
    }
  ' "$sums_file")"

  if [ -z "$expected" ]; then
    warn "$(msg "SHA256SUMS 中未找到对应条目，跳过哈希比对" "Asset entry not found in SHA256SUMS; skipping hash check"): ${asset_name}"
    return 0
  fi

  local actual
  actual="$(compute_sha256 "$archive_file" | tr '[:upper:]' '[:lower:]')"

  if [ "$actual" != "$expected" ]; then
    err "$(msg "SHA-256 完整性校验失败！" "SHA-256 checksum verification FAILED!")"
    err "Expected: $expected"
    err "Actual  : $actual"
    return 1
  fi

  ok "$(msg "SHA-256 完整性校验通过" "SHA-256 checksum verified") (${actual:0:16}...)"
  return 0
}

get_installed_version() {
  if [ ! -x "$CORE_BIN" ]; then
    msg "未安装" "not installed"
    return 0
  fi
  local ver
  ver="$("$CORE_BIN" --version 2>/dev/null | head -n 1 | awk '{print $NF}' || true)"
  if [ -z "$ver" ]; then
    msg "已安装" "installed"
  else
    printf '%s' "$ver"
  fi
}

# ------------------------------------------------------------------------------
# Install & Upgrade EasyTier Binaries (Core + CLI + Web-Embed)
# ------------------------------------------------------------------------------

resolve_nightly_asset_from_sums() {
  local sums_file="$1"
  local arch
  arch="$(detect_arch)"
  local prefix="easytier-${OS_TYPE}-${arch}-"
  awk -v pfx="$prefix" '
    NF >= 2 {
      fname = $2
      sub(/^\*/, "", fname)
      if (index(fname, pfx) == 1 && fname ~ /\.zip$/) {
        print fname
        exit
      }
    }
  ' "$sums_file"
}

install_easytier_core() {
  local target_version="${1:-}"
  ensure_dependencies
  load_state

  if [ -z "$target_version" ]; then
    info "$(msg "正在查询 EasyTier 官方最新版本..." "Querying latest official EasyTier release...")"
    target_version="$(fetch_latest_version)"
  fi

  local work_dir
  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/easytier-install.XXXXXX")"

  local release_tag asset_name base_release_url zip_url sums_url sums_downloaded=0
  if [ "$target_version" = "nightly" ] || [ "$target_version" = "Nightly" ]; then
    release_tag="nightly"
    base_release_url="https://github.com/${UPSTREAM_REPO}/releases/download/nightly"
    sums_url="$(build_download_url "${base_release_url}/SHA256SUMS")"
    info "$(msg "正在拉取 Nightly 构建清单 (SHA256SUMS)..." "Fetching Nightly build manifest (SHA256SUMS)...")"
    if http_get_file "$sums_url" "${work_dir}/SHA256SUMS" 2>/dev/null; then
      sums_downloaded=1
      asset_name="$(resolve_nightly_asset_from_sums "${work_dir}/SHA256SUMS")"
    fi
    if [ -z "${asset_name:-}" ]; then
      local fallback_ver
      fallback_ver="$(fetch_latest_version)"
      asset_name="$(resolve_asset_name "$fallback_ver")"
    fi
  else
    case "$target_version" in
      v*) release_tag="$target_version" ;;
      *)  release_tag="v${target_version}" ;;
    esac
    asset_name="$(resolve_asset_name "$release_tag")"
    base_release_url="https://github.com/${UPSTREAM_REPO}/releases/download/${release_tag}"
    sums_url="$(build_download_url "${base_release_url}/SHA256SUMS")"
  fi

  zip_url="$(build_download_url "${base_release_url}/${asset_name}")"

  info "$(msg "目标版本" "Target release"): ${release_tag} (${OS_TYPE}/$(detect_arch))"
  info "$(msg "下载地址" "Download URL"): ${zip_url}"

  if ! http_get_file "$zip_url" "${work_dir}/${asset_name}"; then
    rm -rf "$work_dir"
    die "$(msg "下载失败，请检查网络连接或使用 'et proxy' 配置加速镜像" "Download failed; check network or configure a mirror via 'et proxy'")"
  fi

  if [ "$sums_downloaded" -eq 1 ] || http_get_file "$sums_url" "${work_dir}/SHA256SUMS" 2>/dev/null; then
    if ! verify_asset_checksum "${work_dir}/${asset_name}" "$asset_name" "${work_dir}/SHA256SUMS"; then
      rm -rf "$work_dir"
      exit 1
    fi
  else
    warn "$(msg "未能下载 SHA256SUMS，跳过远程校验" "Could not fetch SHA256SUMS; skipping remote checksum")"
  fi

  mkdir -p "${work_dir}/extracted"
  unzip -q "${work_dir}/${asset_name}" -d "${work_dir}/extracted"

  local found_core found_cli found_web_embed
  found_core="$(find "${work_dir}/extracted" -type f -name 'easytier-core' | head -n 1 || true)"
  found_cli="$(find "${work_dir}/extracted" -type f -name 'easytier-cli' | head -n 1 || true)"
  found_web_embed="$(find "${work_dir}/extracted" -type f -name 'easytier-web-embed' | head -n 1 || true)"

  if [ -z "$found_core" ] || [ -z "$found_cli" ]; then
    rm -rf "$work_dir"
    die "$(msg "压缩包结构异常，未找到 easytier-core 或 easytier-cli" "Archive missing easytier-core or easytier-cli")"
  fi

  local core_was_running=0
  local web_was_running=0
  if is_service_running; then
    core_was_running=1
    info "$(msg "检测到节点服务正在运行，升级前先暂停服务..." "Stopping running EasyTier node service before upgrade...")"
    service_stop || true
  fi
  if is_web_service_running; then
    web_was_running=1
    info "$(msg "检测到 ET-Web 面板服务正在运行，升级前先暂停服务..." "Stopping running ET-Web console service before upgrade...")"
    web_service_stop || true
  fi

  mkdir -p "${INSTALL_DIR}/bin" "$BIN_DIR"
  install -m 0755 "$found_core" "$CORE_BIN"
  install -m 0755 "$found_cli" "$CLI_BIN"
  ln -sfn "$CORE_BIN" "${BIN_DIR}/easytier-core"
  ln -sfn "$CLI_BIN" "${BIN_DIR}/easytier-cli"

  if [ -n "$found_web_embed" ]; then
    install -m 0755 "$found_web_embed" "$WEB_EMBED_BIN"
    ln -sfn "$WEB_EMBED_BIN" "${BIN_DIR}/easytier-web-embed"
  fi

  if [ "$OS_TYPE" = "macos" ] && command -v xattr >/dev/null 2>&1; then
    xattr -dr com.apple.quarantine "${INSTALL_DIR}/bin" 2>/dev/null || true
  fi

  rm -rf "$work_dir"

  if [ -x "$WEB_EMBED_BIN" ]; then
    ok "EasyTier ${release_tag} (core / cli / web-embed) -> ${INSTALL_DIR}/bin"
  else
    ok "EasyTier ${release_tag} (core / cli) -> ${INSTALL_DIR}/bin"
  fi

  if [ "$web_was_running" -eq 1 ]; then
    info "$(msg "正在恢复启动 ET-Web 面板服务..." "Restarting ET-Web console service...")"
    web_service_start
  fi
  if [ "$core_was_running" -eq 1 ]; then
    info "$(msg "正在恢复启动 EasyTier 节点服务..." "Restarting EasyTier node service...")"
    service_start
  fi
}

# ------------------------------------------------------------------------------
# Validation & Multi-Tunnel TOML Generation
# ------------------------------------------------------------------------------

toml_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '%s' "$s"
}

xml_escape() {
  local s="$1"
  s="${s//&/&amp;}"
  s="${s//</&lt;}"
  s="${s//>/&gt;}"
  s="${s//\"/&quot;}"
  printf '%s' "$s"
}

validate_ipv4_cidr() {
  local input="$1"
  local ip_part prefix_part

  case "$input" in
    */*)
      ip_part="${input%%/*}"
      prefix_part="${input#*/}"
      ;;
    *)
      ip_part="$input"
      prefix_part="24"
      ;;
  esac

  case "$prefix_part" in
    ''|*[!0-9]*) return 1 ;;
  esac
  if [ "$prefix_part" -lt 1 ] || [ "$prefix_part" -gt 32 ]; then
    return 1
  fi

  local IFS='.'
  # shellcheck disable=SC2206
  local octets=($ip_part)
  if [ "${#octets[@]}" -ne 4 ]; then
    return 1
  fi

  local oct
  for oct in "${octets[@]}"; do
    case "$oct" in
      ''|*[!0-9]*) return 1 ;;
    esac
    if [ "$oct" -lt 0 ] || [ "$oct" -gt 255 ]; then
      return 1
    fi
  done

  printf '%s/%s' "$ip_part" "$prefix_part"
  return 0
}

validate_peer_uri() {
  local uri="$1"
  case "$uri" in
    tcp://*|udp://*|ws://*|wss://*|wg://*|quic://*|faketcp://*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

validate_port() {
  local p="$1"
  case "$p" in
    ''|*[!0-9]*) return 1 ;;
  esac
  if [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
    return 1
  fi
  return 0
}

normalize_socks5_uri() {
  local raw="$1"
  case "$raw" in
    socks5://*)
      printf '%s' "$raw"
      return 0
      ;;
    *[!0-9]*|'')
      return 1
      ;;
    *)
      if validate_port "$raw"; then
        printf 'socks5://0.0.0.0:%s' "$raw"
        return 0
      fi
      return 1
      ;;
  esac
}

validate_protocol() {
  local proto
  proto="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$proto" in
    udp|tcp|ws|wss|wg|quic|faketcp)
      printf '%s' "$proto"
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

validate_web_cfg_protocol() {
  local proto
  proto="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$proto" in
    udp|tcp|ws)
      printf '%s' "$proto"
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

read_config_field() {
  local key="$1"
  if [ ! -f "$CONFIG_FILE" ]; then
    return 0
  fi
  sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*\"\(.*\)\"[[:space:]]*$/\1/p" "$CONFIG_FILE" | head -n 1
}

write_toml_config() {
  local net_name="$1"
  local net_secret="$2"
  local dhcp_mode="$3"
  local ipv4_cidr="$4"
  local node_hostname="$5"
  local private_mode="$6"
  local latency_first="$7"
  local accept_dns="$8"
  local peers_csv="$9"
  local subnets_csv="${10}"
  local enable_ipv6="${11:-true}"
  local default_proto="${12:-udp}"
  local socks5_uri="${13:-}"
  local main_port="${14:-11010}"
  local wg_port="${15:-}"

  local ws_port=$((main_port + 1))
  local wss_port=$((main_port + 2))
  if [ -z "$wg_port" ]; then
    wg_port=$((main_port + 3))
  fi

  mkdir -p "$CONF_DIR"
  if [ -f "$CONFIG_FILE" ]; then
    cp -p "$CONFIG_FILE" "${CONFIG_FILE}.bak"
  fi

  local esc_name esc_secret esc_host esc_ip esc_socks5 esc_proto
  esc_name="$(toml_escape "$net_name")"
  esc_secret="$(toml_escape "$net_secret")"
  esc_host="$(toml_escape "$node_hostname")"
  esc_ip="$(toml_escape "$ipv4_cidr")"
  esc_socks5="$(toml_escape "$socks5_uri")"
  esc_proto="$(toml_escape "$default_proto")"

  local old_umask
  old_umask="$(umask)"
  umask 077

  {
    printf '# Generated by easytier-manager (et v%s)\n' "$MANAGER_VERSION"
    if [ -n "$esc_host" ]; then
      printf 'hostname = "%s"\n' "$esc_host"
    fi

    if [ "$dhcp_mode" = "true" ]; then
      printf 'dhcp = true\n'
    else
      printf 'dhcp = false\n'
      if [ -n "$esc_ip" ]; then
        printf 'ipv4 = "%s"\n' "$esc_ip"
      fi
    fi

    # Full multi-tunnel listener matrix (TCP / UDP / WS / WSS / WG across IPv4 & IPv6)
    printf 'listeners = [\n'
    printf '  "tcp://0.0.0.0:%s",\n' "$main_port"
    printf '  "udp://0.0.0.0:%s",\n' "$main_port"
    printf '  "ws://0.0.0.0:%s/",\n' "$ws_port"
    printf '  "wss://0.0.0.0:%s/",\n' "$wss_port"
    printf '  "wg://0.0.0.0:%s",\n' "$wg_port"
    if [ "$enable_ipv6" = "true" ]; then
      printf '  "tcp://[::]:%s",\n' "$main_port"
      printf '  "udp://[::]:%s",\n' "$main_port"
      printf '  "ws://[::]:%s/",\n' "$ws_port"
      printf '  "wss://[::]:%s/",\n' "$wss_port"
      printf '  "wg://[::]:%s",\n' "$wg_port"
    fi
    printf ']\n'

    if [ -n "$esc_socks5" ]; then
      printf 'socks5_proxy = "%s"\n' "$esc_socks5"
    fi

    printf '\n[network_identity]\n'
    printf 'network_name = "%s"\n' "$esc_name"
    printf 'network_secret = "%s"\n' "$esc_secret"

    if [ -n "$peers_csv" ]; then
      local peer_item
      local IFS=','
      # shellcheck disable=SC2206
      local peer_list=($peers_csv)
      unset IFS
      if [ "${#peer_list[@]}" -gt 0 ]; then
        for peer_item in "${peer_list[@]}"; do
          peer_item="$(printf '%s' "$peer_item" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
          [ -n "$peer_item" ] || continue
          printf '\n[[peer]]\nuri = "%s"\n' "$(toml_escape "$peer_item")"
        done
      fi
    fi

    if [ -n "$subnets_csv" ]; then
      local subnet_item
      local IFS=','
      # shellcheck disable=SC2206
      local subnet_list=($subnets_csv)
      unset IFS
      if [ "${#subnet_list[@]}" -gt 0 ]; then
        for subnet_item in "${subnet_list[@]}"; do
          subnet_item="$(printf '%s' "$subnet_item" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
          [ -n "$subnet_item" ] || continue
          printf '\n[[proxy_network]]\ncidr = "%s"\n' "$(toml_escape "$subnet_item")"
        done
      fi
    fi

    printf '\n[flags]\n'
    printf 'default_protocol = "%s"\n' "$esc_proto"
    printf 'dev_name = ""\n'
    printf 'enable_encryption = true\n'
    printf 'enable_ipv6 = %s\n' "$enable_ipv6"
    printf 'mtu = 1380\n'
    printf 'private_mode = %s\n' "$private_mode"
    printf 'latency_first = %s\n' "$latency_first"
    printf 'enable_kcp_proxy = true\n'
    printf 'enable_quic_proxy = true\n'
    if [ "$accept_dns" = "true" ]; then
      printf 'accept_dns = true\n'
    fi
  } > "$CONFIG_FILE"

  umask "$old_umask"
  chmod 0600 "$CONFIG_FILE"
}

# ------------------------------------------------------------------------------
# Node & ET-Web Service Definition Renderers (systemd / OpenRC / launchd)
# ------------------------------------------------------------------------------

build_core_cmd_args() {
  load_state
  if [ "$NODE_MODE" = "web" ]; then
    if [ -n "$WEB_NODE_HOSTNAME" ]; then
      printf -- '-w %s --state-dir %s --hostname %s' "$WEB_CONFIG_SERVER" "$NODE_STATE_DIR" "$WEB_NODE_HOSTNAME"
    else
      printf -- '-w %s --state-dir %s' "$WEB_CONFIG_SERVER" "$NODE_STATE_DIR"
    fi
  else
    printf -- '-c %s' "$CONFIG_FILE"
  fi
}

render_systemd_unit() {
  local args
  args="$(build_core_cmd_args)"
  cat <<EOF
[Unit]
Description=EasyTier Decentralized Mesh VPN Node
After=network-online.target syslog.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${CORE_BIN} ${args}
Restart=always
RestartSec=5
LimitNOFILE=1048576
WorkingDirectory=${CONF_DIR}

[Install]
WantedBy=multi-user.target
EOF
}

render_openrc_script() {
  local args
  args="$(build_core_cmd_args)"
  cat <<EOF
#!/sbin/openrc-run

name="easytier"
description="EasyTier Decentralized Mesh VPN Node"
supervisor="supervise-daemon"
command="${CORE_BIN}"
command_args="${args}"
respawn_delay=5
respawn_max=0
output_log="${LOG_DIR}/easytier.out.log"
error_log="${LOG_DIR}/easytier.err.log"

depend() {
    need net
    after firewall
}

start_pre() {
    checkpath --directory --mode 0755 "${LOG_DIR}"
}
EOF
}

render_launchd_plist() {
  load_state
  local esc_core esc_conf esc_log
  esc_core="$(xml_escape "$CORE_BIN")"
  esc_conf="$(xml_escape "$CONF_DIR")"
  esc_log="$(xml_escape "$LOG_DIR")"

  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LAUNCHD_CORE_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${esc_core}</string>
EOF

  if [ "$NODE_MODE" = "web" ]; then
    printf '    <string>-w</string>\n'
    printf '    <string>%s</string>\n' "$(xml_escape "$WEB_CONFIG_SERVER")"
    printf '    <string>--state-dir</string>\n'
    printf '    <string>%s</string>\n' "$(xml_escape "$NODE_STATE_DIR")"
    if [ -n "$WEB_NODE_HOSTNAME" ]; then
      printf '    <string>--hostname</string>\n'
      printf '    <string>%s</string>\n' "$(xml_escape "$WEB_NODE_HOSTNAME")"
    fi
  else
    printf '    <string>-c</string>\n'
    printf '    <string>%s</string>\n' "$(xml_escape "$CONFIG_FILE")"
  fi

  cat <<EOF
  </array>
  <key>WorkingDirectory</key>
  <string>${esc_conf}</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${esc_log}/easytier.out.log</string>
  <key>StandardErrorPath</key>
  <string>${esc_log}/easytier.err.log</string>
</dict>
</plist>
EOF
}

build_web_cmd_args() {
  load_web_state
  local args="-d ${WEB_DB_FILE} -a ${WEB_API_PORT} -c ${WEB_CFG_PORT} -p ${WEB_CFG_PROTO}"
  if [ -n "$WEB_PUBLIC_HOST" ]; then
    args="${args} --config-server-host ${WEB_PUBLIC_HOST}"
  fi
  if [ "$WEB_DISABLE_REG" = "true" ]; then
    args="${args} --disable-registration"
  fi
  printf '%s' "$args"
}

render_web_systemd_unit() {
  local args
  args="$(build_web_cmd_args)"
  cat <<EOF
[Unit]
Description=EasyTier Self-Hosted Web Console & Config Server
After=network-online.target syslog.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${WEB_EMBED_BIN} ${args}
Restart=always
RestartSec=5
LimitNOFILE=1048576
WorkingDirectory=${CONF_DIR}

[Install]
WantedBy=multi-user.target
EOF
}

render_web_openrc_script() {
  local args
  args="$(build_web_cmd_args)"
  cat <<EOF
#!/sbin/openrc-run

name="easytier-web"
description="EasyTier Self-Hosted Web Console & Config Server"
supervisor="supervise-daemon"
command="${WEB_EMBED_BIN}"
command_args="${args}"
respawn_delay=5
respawn_max=0
output_log="${LOG_DIR}/easytier-web.out.log"
error_log="${LOG_DIR}/easytier-web.err.log"

depend() {
    need net
    after firewall
}

start_pre() {
    checkpath --directory --mode 0755 "${LOG_DIR}"
}
EOF
}

render_web_launchd_plist() {
  load_web_state
  local esc_bin esc_db esc_conf esc_log
  esc_bin="$(xml_escape "$WEB_EMBED_BIN")"
  esc_db="$(xml_escape "$WEB_DB_FILE")"
  esc_conf="$(xml_escape "$CONF_DIR")"
  esc_log="$(xml_escape "$LOG_DIR")"

  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LAUNCHD_WEB_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${esc_bin}</string>
    <string>-d</string>
    <string>${esc_db}</string>
    <string>-a</string>
    <string>${WEB_API_PORT}</string>
    <string>-c</string>
    <string>${WEB_CFG_PORT}</string>
    <string>-p</string>
    <string>${WEB_CFG_PROTO}</string>
EOF

  if [ -n "$WEB_PUBLIC_HOST" ]; then
    printf '    <string>--config-server-host</string>\n'
    printf '    <string>%s</string>\n' "$(xml_escape "$WEB_PUBLIC_HOST")"
  fi
  if [ "$WEB_DISABLE_REG" = "true" ]; then
    printf '    <string>--disable-registration</string>\n'
  fi

  cat <<EOF
  </array>
  <key>WorkingDirectory</key>
  <string>${esc_conf}</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${esc_log}/easytier-web.out.log</string>
  <key>StandardErrorPath</key>
  <string>${esc_log}/easytier-web.err.log</string>
</dict>
</plist>
EOF
}

# ------------------------------------------------------------------------------
# Native Service Control (Node Daemon)
# ------------------------------------------------------------------------------

install_service_definition() {
  local init_sys
  init_sys="$(detect_init_system)"
  mkdir -p "$LOG_DIR" "$CONF_DIR" "$NODE_STATE_DIR"

  case "$init_sys" in
    systemd)
      mkdir -p "$(dirname "$SYSTEMD_CORE_UNIT")"
      render_systemd_unit > "$SYSTEMD_CORE_UNIT"
      chmod 0644 "$SYSTEMD_CORE_UNIT"
      systemctl daemon-reload
      ;;
    openrc)
      mkdir -p "$(dirname "$OPENRC_CORE_INIT")"
      render_openrc_script > "$OPENRC_CORE_INIT"
      chmod 0755 "$OPENRC_CORE_INIT"
      ;;
    launchd)
      mkdir -p "$(dirname "$LAUNCHD_CORE_PLIST")"
      render_launchd_plist > "$LAUNCHD_CORE_PLIST"
      chmod 0644 "$LAUNCHD_CORE_PLIST"
      chown root:wheel "$LAUNCHD_CORE_PLIST" 2>/dev/null || true
      ;;
    *)
      die "$(msg "未检测到受支持的服务管理器 (systemd / OpenRC / launchd)" "No supported init manager found (systemd / OpenRC / launchd)")"
      ;;
  esac
}

is_service_running() {
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl is-active --quiet easytier 2>/dev/null
      ;;
    openrc)
      rc-service easytier status >/dev/null 2>&1
      ;;
    launchd)
      launchctl print "system/${LAUNCHD_CORE_LABEL}" 2>/dev/null | grep -q 'state = running'
      ;;
    *)
      return 1
      ;;
  esac
}

is_service_enabled() {
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl is-enabled --quiet easytier 2>/dev/null
      ;;
    openrc)
      rc-update show default 2>/dev/null | grep -q '[[:space:]]easytier[[:space:]]'
      ;;
    launchd)
      [ -f "$LAUNCHD_CORE_PLIST" ]
      ;;
    *)
      return 1
      ;;
  esac
}

cleanup_conflicting_legacy_daemons() {
  local legacy_plist legacy_label
  for legacy_label in "com.easytier.core" "com.easytier.service" "com.easytier.daemon"; do
    legacy_plist="${ET_ROOT_PREFIX}/Library/LaunchDaemons/${legacy_label}.plist"
    if [ -f "$legacy_plist" ]; then
      info "$(msg "检测到旧版冲突 LaunchDaemon，正在自动停用并清理" "Removing conflicting legacy LaunchDaemon"): ${legacy_plist}"
      if [ "$(detect_init_system)" = "launchd" ] && command -v launchctl >/dev/null 2>&1; then
        launchctl bootout "system/${legacy_label}" >/dev/null 2>&1 || true
        launchctl unload "$legacy_plist" >/dev/null 2>&1 || true
      fi
      rm -f "$legacy_plist"
      ok "$(msg "已移除旧版守护配置" "Removed legacy daemon plist"): ${legacy_plist}"
    fi
  done

  local dropin_dir="${ET_ROOT_PREFIX}/etc/systemd/system/easytier.service.d"
  if [ -d "$dropin_dir" ]; then
    info "$(msg "检测到旧版 systemd 覆盖目录，正在自动清理" "Removing conflicting legacy systemd drop-in directory"): ${dropin_dir}"
    rm -rf "$dropin_dir"
    if [ "$(detect_init_system)" = "systemd" ] && command -v systemctl >/dev/null 2>&1; then
      systemctl daemon-reload 2>/dev/null || true
      systemctl reset-failed easytier.service 2>/dev/null || true
    fi
    ok "$(msg "已清理旧版 systemd 覆盖目录" "Removed legacy systemd drop-in directory"): ${dropin_dir}"
  fi
}

service_start() {
  load_state
  [ -x "$CORE_BIN" ] || die "$(msg "尚未安装 EasyTier 核心二进制，请先执行 'et install'" "EasyTier core is not installed; run 'et install' first")"
  if [ "$NODE_MODE" = "web" ]; then
    [ -n "$WEB_CONFIG_SERVER" ] || die "$(msg "尚未配置 ET-Web 服务器地址，请先执行 'et join-web'" "ET-Web server URI not set; run 'et join-web' first")"
  else
    [ -f "$CONFIG_FILE" ] || die "$(msg "尚未生成配置文件，请先执行 'et setup' 或 'et join-web'" "Config file missing; run 'et setup' or 'et join-web' first")"
  fi

  cleanup_conflicting_legacy_daemons
  install_service_definition

  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl restart easytier
      ;;
    openrc)
      rc-service easytier restart 2>/dev/null || rc-service easytier start
      ;;
    launchd)
      launchctl bootout "system/${LAUNCHD_CORE_LABEL}" >/dev/null 2>&1 || true
      if ! launchctl bootstrap system "$LAUNCHD_CORE_PLIST" >/dev/null 2>&1; then
        launchctl load -w "$LAUNCHD_CORE_PLIST"
      fi
      launchctl kickstart -k "system/${LAUNCHD_CORE_LABEL}" >/dev/null 2>&1 || true
      ;;
    *)
      die "$(msg "当前系统不支持服务管理" "Service management is not supported on this host")"
      ;;
  esac
  ok "$(msg "EasyTier 节点服务已启动" "EasyTier node service started") (mode: ${NODE_MODE})"
}

service_stop() {
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl stop easytier 2>/dev/null || true
      ;;
    openrc)
      rc-service easytier stop 2>/dev/null || true
      ;;
    launchd)
      if ! launchctl bootout "system/${LAUNCHD_CORE_LABEL}" >/dev/null 2>&1; then
        launchctl unload "$LAUNCHD_CORE_PLIST" >/dev/null 2>&1 || true
      fi
      ;;
  esac
  ok "$(msg "EasyTier 节点服务已停止" "EasyTier node service stopped")"
}

service_restart() {
  service_stop
  sleep 1
  service_start
}

service_enable() {
  install_service_definition
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl enable easytier >/dev/null
      ;;
    openrc)
      rc-update add easytier default >/dev/null
      ;;
    launchd)
      ;;
  esac
  ok "$(msg "已开启 EasyTier 节点开机自启" "Enabled EasyTier node autostart on boot")"
}

service_disable() {
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl disable easytier >/dev/null 2>&1 || true
      ;;
    openrc)
      rc-update del easytier default >/dev/null 2>&1 || true
      ;;
    launchd)
      launchctl bootout "system/${LAUNCHD_CORE_LABEL}" >/dev/null 2>&1 || true
      rm -f "$LAUNCHD_CORE_PLIST"
      ;;
  esac
  ok "$(msg "已取消 EasyTier 节点开机自启" "Disabled EasyTier node autostart")"
}

service_status() {
  local init_sys
  init_sys="$(detect_init_system)"
  printf '%s=== %s (%s) ===%s\n' "$C_BOLD" "$(msg "EasyTier 节点服务状态" "EasyTier Node Service Status")" "$init_sys" "$C_RESET"
  case "$init_sys" in
    systemd)
      systemctl --no-pager -l status easytier || true
      ;;
    openrc)
      rc-service easytier status || true
      ;;
    launchd)
      if [ -f "$LAUNCHD_CORE_PLIST" ]; then
        launchctl print "system/${LAUNCHD_CORE_LABEL}" 2>/dev/null | head -n 35 || echo "$(msg "服务未加载" "Service not loaded")"
      else
        echo "$(msg "LaunchDaemon 尚未注册" "LaunchDaemon not registered") (${LAUNCHD_CORE_PLIST})"
      fi
      ;;
    *)
      echo "$(msg "未知服务管理器" "Unknown service manager")"
      ;;
  esac
}

service_logs() {
  local follow="${1:-}"
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      if [ "$follow" = "-f" ]; then
        journalctl -u easytier -n 60 -f
      else
        journalctl -u easytier -n 60 --no-pager
      fi
      ;;
    openrc|launchd)
      mkdir -p "$LOG_DIR"
      touch "${LOG_DIR}/easytier.out.log" "${LOG_DIR}/easytier.err.log"
      if [ "$follow" = "-f" ]; then
        tail -n 50 -f "${LOG_DIR}/easytier.out.log" "${LOG_DIR}/easytier.err.log"
      else
        tail -n 50 "${LOG_DIR}/easytier.out.log" "${LOG_DIR}/easytier.err.log"
      fi
      ;;
    *)
      die "$(msg "当前环境不支持日志查看" "Log viewing is unsupported in this environment")"
      ;;
  esac
}

# ------------------------------------------------------------------------------
# Native Service Control (Self-Hosted ET-Web Daemon)
# ------------------------------------------------------------------------------

install_web_service_definition() {
  local init_sys
  init_sys="$(detect_init_system)"
  mkdir -p "$LOG_DIR" "$CONF_DIR"

  case "$init_sys" in
    systemd)
      mkdir -p "$(dirname "$SYSTEMD_WEB_UNIT")"
      render_web_systemd_unit > "$SYSTEMD_WEB_UNIT"
      chmod 0644 "$SYSTEMD_WEB_UNIT"
      systemctl daemon-reload
      ;;
    openrc)
      mkdir -p "$(dirname "$OPENRC_WEB_INIT")"
      render_web_openrc_script > "$OPENRC_WEB_INIT"
      chmod 0755 "$OPENRC_WEB_INIT"
      ;;
    launchd)
      mkdir -p "$(dirname "$LAUNCHD_WEB_PLIST")"
      render_web_launchd_plist > "$LAUNCHD_WEB_PLIST"
      chmod 0644 "$LAUNCHD_WEB_PLIST"
      chown root:wheel "$LAUNCHD_WEB_PLIST" 2>/dev/null || true
      ;;
    *)
      die "$(msg "未检测到受支持的服务管理器" "No supported service manager found")"
      ;;
  esac
}

is_web_service_running() {
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl is-active --quiet easytier-web 2>/dev/null
      ;;
    openrc)
      rc-service easytier-web status >/dev/null 2>&1
      ;;
    launchd)
      launchctl print "system/${LAUNCHD_WEB_LABEL}" 2>/dev/null | grep -q 'state = running'
      ;;
    *)
      return 1
      ;;
  esac
}

web_service_start() {
  [ -x "$WEB_EMBED_BIN" ] || die "$(msg "尚未安装 easytier-web-embed，请先执行 'et install'" "easytier-web-embed not found; run 'et install' first")"
  load_web_state
  install_web_service_definition

  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl enable easytier-web >/dev/null 2>&1 || true
      systemctl restart easytier-web
      ;;
    openrc)
      rc-update add easytier-web default >/dev/null 2>&1 || true
      rc-service easytier-web restart 2>/dev/null || rc-service easytier-web start
      ;;
    launchd)
      launchctl bootout "system/${LAUNCHD_WEB_LABEL}" >/dev/null 2>&1 || true
      if ! launchctl bootstrap system "$LAUNCHD_WEB_PLIST" >/dev/null 2>&1; then
        launchctl load -w "$LAUNCHD_WEB_PLIST"
      fi
      launchctl kickstart -k "system/${LAUNCHD_WEB_LABEL}" >/dev/null 2>&1 || true
      ;;
    *)
      die "$(msg "当前系统不支持服务管理" "Service management unsupported on this host")"
      ;;
  esac
  ok "$(msg "ET-Web 控制台服务已启动并设为开机自启" "ET-Web console service started and enabled on boot")"
}

web_service_stop() {
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl stop easytier-web 2>/dev/null || true
      ;;
    openrc)
      rc-service easytier-web stop 2>/dev/null || true
      ;;
    launchd)
      if ! launchctl bootout "system/${LAUNCHD_WEB_LABEL}" >/dev/null 2>&1; then
        launchctl unload "$LAUNCHD_WEB_PLIST" >/dev/null 2>&1 || true
      fi
      ;;
  esac
  ok "$(msg "ET-Web 控制台服务已停止" "ET-Web console service stopped")"
}

web_service_disable() {
  web_service_stop
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl disable easytier-web >/dev/null 2>&1 || true
      rm -f "$SYSTEMD_WEB_UNIT"
      systemctl daemon-reload 2>/dev/null || true
      ;;
    openrc)
      rc-update del easytier-web default >/dev/null 2>&1 || true
      rm -f "$OPENRC_WEB_INIT"
      ;;
    launchd)
      rm -f "$LAUNCHD_WEB_PLIST"
      ;;
  esac
  ok "$(msg "已移除 ET-Web 后台服务（SQLite 数据库已保留）" "Removed ET-Web background service (SQLite database preserved)")"
}

web_service_status() {
  load_web_state
  local init_sys
  init_sys="$(detect_init_system)"
  printf '%s=== %s (%s) ===%s\n' "$C_BOLD" "$(msg "ET-Web 控制台服务状态" "ET-Web Console Service Status")" "$init_sys" "$C_RESET"
  printf '  %-18s : TCP %s\n' "$(msg "面板与 API 端口" "Web & API Port")" "$WEB_API_PORT"
  printf '  %-18s : %s %s\n' "$(msg "配置同步端口" "Config Sync Port")" "$WEB_CFG_PROTO" "$WEB_CFG_PORT"
  printf '  %-18s : %s\n' "$(msg "禁止新用户注册" "Registration Lock")" "$WEB_DISABLE_REG"
  printf '  %-18s : %s\n\n' "$(msg "SQLite 数据库" "SQLite Database")" "$WEB_DB_FILE"
  case "$init_sys" in
    systemd)
      systemctl --no-pager -l status easytier-web || true
      ;;
    openrc)
      rc-service easytier-web status || true
      ;;
    launchd)
      if [ -f "$LAUNCHD_WEB_PLIST" ]; then
        launchctl print "system/${LAUNCHD_WEB_LABEL}" 2>/dev/null | head -n 30 || echo "$(msg "服务未加载" "Service not loaded")"
      else
        echo "$(msg "ET-Web LaunchDaemon 尚未注册" "ET-Web LaunchDaemon not registered")"
      fi
      ;;
  esac
}

web_service_logs() {
  local follow="${1:-}"
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      if [ "$follow" = "-f" ]; then
        journalctl -u easytier-web -n 60 -f
      else
        journalctl -u easytier-web -n 60 --no-pager
      fi
      ;;
    openrc|launchd)
      mkdir -p "$LOG_DIR"
      touch "${LOG_DIR}/easytier-web.out.log" "${LOG_DIR}/easytier-web.err.log"
      if [ "$follow" = "-f" ]; then
        tail -n 50 -f "${LOG_DIR}/easytier-web.out.log" "${LOG_DIR}/easytier-web.err.log"
      else
        tail -n 50 "${LOG_DIR}/easytier-web.out.log" "${LOG_DIR}/easytier-web.err.log"
      fi
      ;;
    *)
      die "$(msg "当前环境不支持日志查看" "Log viewing unsupported")"
      ;;
  esac
}

# ------------------------------------------------------------------------------
# Mode 1: Local Multi-Tunnel TOML Setup (Interactive & CLI)
# ------------------------------------------------------------------------------

setup_interactive() {
  if [ ! -x "$CORE_BIN" ] && [ "${ET_SKIP_BINARY_INSTALL:-0}" != "1" ]; then
    info "$(msg "未检测到 EasyTier 核心组件，先自动为您安装..." "EasyTier core not found; installing automatically...")"
    install_easytier_core ""
  fi

  load_state
  local cur_name cur_secret cur_host
  cur_name="$(read_config_field "network_name")"
  cur_secret="$(read_config_field "network_secret")"
  cur_host="$(read_config_field "hostname")"
  if [ -z "$cur_host" ]; then
    cur_host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo "easytier-node")"
  fi

  printf '\n%s=== %s ===%s\n' "$C_BOLD" "$(msg "EasyTier 多隧道组网配置向导 (本地 TOML 模式)" "EasyTier Multi-Tunnel Setup Wizard (Local TOML Mode)")" "$C_RESET"
  printf '%s\n\n' "$(msg "提示: 默认自动开启 TCP / UDP / WS / WSS / WG 全协议双栈监听。" "Note: Enables TCP / UDP / WS / WSS / WG dual-stack listeners by default.")"

  local net_name=""
  while [ -z "$net_name" ]; do
    net_name="$(prompt_line "$(msg "1. 网络名称 (network_name)" "1. Network name (network_name)")" "$cur_name")"
    [ -n "$net_name" ] || warn "$(msg "网络名称不能为空" "Network name cannot be empty")"
  done

  local net_secret=""
  while [ -z "$net_secret" ]; do
    net_secret="$(prompt_secret "$(msg "2. 网络密钥 (network_secret)" "2. Network secret (network_secret)")" "$cur_secret")"
    [ -n "$net_secret" ] || warn "$(msg "网络密钥不能为空" "Network secret cannot be empty")"
  done

  local node_hostname
  node_hostname="$(prompt_line "$(msg "3. 本机节点名称 (hostname)" "3. Node hostname")" "$cur_host")"

  local dhcp_mode="true"
  local ipv4_cidr=""
  local raw_ip
  while true; do
    raw_ip="$(prompt_line "$(msg "4. 虚拟 IPv4 (留空=DHCP；如 192.168.240.10/24=固定 IP；none=纯中继无 IP)" "4. Virtual IPv4 (empty=DHCP; e.g. 192.168.240.10/24=static; none=relay only)")" "")"
    if [ -z "$raw_ip" ]; then
      dhcp_mode="true"
      ipv4_cidr=""
      break
    fi
    if [ "$raw_ip" = "none" ] || [ "$raw_ip" = "NONE" ]; then
      dhcp_mode="false"
      ipv4_cidr=""
      break
    fi
    if ipv4_cidr="$(validate_ipv4_cidr "$raw_ip")"; then
      dhcp_mode="false"
      break
    fi
    warn "$(msg "IPv4 格式无效，请输入如 192.168.240.10/24 或 none" "Invalid IPv4; enter e.g. 192.168.240.10/24 or none")"
  done

  printf '\n%s\n' "$(msg "对端节点 (Peers) 说明: 多个地址用逗号分隔，输入 none 表示不主动连其他节点。" "Peers: comma-separated URIs (wss://, wg://, tcp://, udp://), or 'none' for standalone hub.")"

  local peers_input peers_csv=""
  while true; do
    peers_input="$(prompt_line "$(msg "5. 对端节点地址" "5. Peer URIs")" "$DEFAULT_PUBLIC_PEER")"
    if [ "$peers_input" = "none" ] || [ "$peers_input" = "NONE" ]; then
      peers_csv=""
      break
    fi

    local valid_all=1
    local p_item
    local IFS=','
    # shellcheck disable=SC2206
    local p_arr=($peers_input)
    unset IFS
    if [ "${#p_arr[@]}" -gt 0 ]; then
      for p_item in "${p_arr[@]}"; do
        p_item="$(printf '%s' "$p_item" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        [ -n "$p_item" ] || continue
        if ! validate_peer_uri "$p_item"; then
          warn "$(msg "无效的节点 URI" "Invalid peer URI"): ${p_item}"
          valid_all=0
          break
        fi
      done
    fi
    if [ "$valid_all" -eq 1 ]; then
      peers_csv="$peers_input"
      break
    fi
  done

  local subnets_csv=""
  while true; do
    local sub_input
    sub_input="$(prompt_line "$(msg "6. 子网代理 CIDR (可选，如 192.168.1.0/24，留空不启用)" "6. Subnet proxy CIDRs (optional, comma-separated, Enter to skip)")" "")"
    if [ -z "$sub_input" ]; then
      subnets_csv=""
      break
    fi
    local sub_ok=1
    local s_item norm_list=()
    local IFS=','
    # shellcheck disable=SC2206
    local s_arr=($sub_input)
    unset IFS
    if [ "${#s_arr[@]}" -gt 0 ]; then
      for s_item in "${s_arr[@]}"; do
        s_item="$(printf '%s' "$s_item" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        [ -n "$s_item" ] || continue
        local norm_cidr
        if ! norm_cidr="$(validate_ipv4_cidr "$s_item")"; then
          warn "$(msg "无效的子网 CIDR" "Invalid subnet CIDR"): ${s_item}"
          sub_ok=0
          break
        fi
        norm_list+=("$norm_cidr")
      done
    fi
    if [ "$sub_ok" -eq 1 ]; then
      local IFS=','
      subnets_csv="${norm_list[*]-}"
      unset IFS
      break
    fi
  done

  local socks5_uri=""
  while true; do
    local raw_socks5
    raw_socks5="$(prompt_line "$(msg "7. SOCKS5 代理端口 (可选，如 7890，留空不启用)" "7. Built-in SOCKS5 proxy port (optional, e.g. 7890, Enter to skip)")" "")"
    if [ -z "$raw_socks5" ] || [ "$raw_socks5" = "none" ]; then
      socks5_uri=""
      break
    fi
    if socks5_uri="$(normalize_socks5_uri "$raw_socks5")"; then
      break
    fi
    warn "$(msg "SOCKS5 格式无效，请输入 1-65535 端口或 socks5://IP:PORT" "Invalid SOCKS5; enter port 1-65535 or socks5://IP:PORT")"
  done

  local default_proto="udp"
  while true; do
    local raw_proto
    raw_proto="$(prompt_line "$(msg "8. 默认传输协议 (udp/tcp/wss/wg/ws/quic)" "8. Default tunnel protocol (udp/tcp/wss/wg/ws/quic)")" "udp")"
    if default_proto="$(validate_protocol "$raw_proto")"; then
      break
    fi
    warn "$(msg "协议无效" "Invalid protocol")"
  done

  local main_port="11010"
  while true; do
    local raw_port
    raw_port="$(prompt_line "$(msg "9. 主监听起始端口 (TCP/UDP=该端口, WS=+1, WSS=+2)" "9. Base listen port (TCP/UDP=base, WS=+1, WSS=+2)")" "11010")"
    if validate_port "$raw_port" && [ "$raw_port" -le 65530 ]; then
      main_port="$raw_port"
      break
    fi
    warn "$(msg "请输入 1 到 65530 之间的端口号" "Enter a valid port between 1 and 65530")"
  done

  local default_wg_port=$((main_port + 3))
  local wg_port="$default_wg_port"
  while true; do
    local raw_wg_port
    raw_wg_port="$(prompt_line "$(msg "10. WireGuard (wg://) 监听端口" "10. WireGuard (wg://) listen port")" "$default_wg_port")"
    if validate_port "$raw_wg_port"; then
      wg_port="$raw_wg_port"
      break
    fi
    warn "$(msg "请输入 1 到 65535 之间的端口号" "Enter a valid port between 1 and 65535")"
  done

  local enable_ipv6="true"
  if ! prompt_yes_no "$(msg "11. 是否开启 IPv6 全协议双栈监听 ([::])" "11. Enable IPv6 dual-stack listeners ([::])?")" "y"; then
    enable_ipv6="false"
  fi

  local private_mode="false"
  local default_priv="n"
  if [ "$peers_csv" != "$DEFAULT_PUBLIC_PEER" ]; then
    default_priv="y"
  fi
  if prompt_yes_no "$(msg "12. 是否开启私有模式 (private_mode)" "12. Enable private mode (private_mode)?")" "$default_priv"; then
    private_mode="true"
  fi

  local latency_first="true"
  if ! prompt_yes_no "$(msg "13. 是否开启延迟优先路由 (latency_first)" "13. Enable latency-first routing?")" "y"; then
    latency_first="false"
  fi

  local accept_dns="false"
  if prompt_yes_no "$(msg "14. 是否启用 Magic DNS (--accept-dns)" "14. Enable Magic DNS (--accept-dns)?")" "n"; then
    accept_dns="true"
  fi

  write_toml_config \
    "$net_name" \
    "$net_secret" \
    "$dhcp_mode" \
    "$ipv4_cidr" \
    "$node_hostname" \
    "$private_mode" \
    "$latency_first" \
    "$accept_dns" \
    "$peers_csv" \
    "$subnets_csv" \
    "$enable_ipv6" \
    "$default_proto" \
    "$socks5_uri" \
    "$main_port" \
    "$wg_port"

  NODE_MODE="toml"
  save_state

  ok "$(msg "多隧道配置文件已生成" "Multi-tunnel config generated"): ${CONFIG_FILE} (0600)"

  if [ "${ET_NO_SERVICE_START:-0}" != "1" ]; then
    service_enable
    service_restart
  fi
}

setup_cli() {
  load_state
  local net_name=""
  local net_secret=""
  local dhcp_mode="true"
  local ipv4_cidr=""
  local node_hostname=""
  local private_mode="false"
  local latency_first="false"
  local accept_dns="false"
  local enable_ipv6="true"
  local default_proto="udp"
  local socks5_uri=""
  local main_port="11010"
  local wg_port=""
  local peers_list=()
  local subnets_list=()
  local no_start=0

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die "--name requires a value"
        net_name="$2"
        shift 2
        ;;
      --secret)
        [ "$#" -ge 2 ] || die "--secret requires a value"
        net_secret="$2"
        shift 2
        ;;
      --dhcp)
        dhcp_mode="true"
        ipv4_cidr=""
        shift
        ;;
      --ipv4)
        [ "$#" -ge 2 ] || die "--ipv4 requires a value"
        ipv4_cidr="$(validate_ipv4_cidr "$2")" || die "Invalid IPv4/CIDR: $2"
        dhcp_mode="false"
        shift 2
        ;;
      --no-ipv4|--relay-only)
        dhcp_mode="false"
        ipv4_cidr=""
        shift
        ;;
      --ipv6)
        enable_ipv6="true"
        shift
        ;;
      --no-ipv6)
        enable_ipv6="false"
        shift
        ;;
      --protocol)
        [ "$#" -ge 2 ] || die "--protocol requires a value"
        default_proto="$(validate_protocol "$2")" || die "Invalid protocol: $2"
        shift 2
        ;;
      --socks5)
        [ "$#" -ge 2 ] || die "--socks5 requires a value"
        socks5_uri="$(normalize_socks5_uri "$2")" || die "Invalid SOCKS5: $2"
        shift 2
        ;;
      --port)
        [ "$#" -ge 2 ] || die "--port requires a value"
        if ! validate_port "$2" || [ "$2" -gt 65530 ]; then
          die "Invalid port: $2"
        fi
        main_port="$2"
        shift 2
        ;;
      --wg-port)
        [ "$#" -ge 2 ] || die "--wg-port requires a value"
        if ! validate_port "$2"; then
          die "Invalid WireGuard port: $2"
        fi
        wg_port="$2"
        shift 2
        ;;
      --hostname)
        [ "$#" -ge 2 ] || die "--hostname requires a value"
        node_hostname="$2"
        shift 2
        ;;
      --peer)
        [ "$#" -ge 2 ] || die "--peer requires a value"
        validate_peer_uri "$2" || die "Invalid peer URI: $2"
        peers_list+=("$2")
        shift 2
        ;;
      --subnet)
        [ "$#" -ge 2 ] || die "--subnet requires a value"
        local norm_sub
        norm_sub="$(validate_ipv4_cidr "$2")" || die "Invalid subnet CIDR: $2"
        subnets_list+=("$norm_sub")
        shift 2
        ;;
      --private-mode)
        private_mode="true"
        shift
        ;;
      --latency-first)
        latency_first="true"
        shift
        ;;
      --accept-dns)
        accept_dns="true"
        shift
        ;;
      --no-start)
        no_start=1
        shift
        ;;
      *)
        die "Unknown setup argument: $1"
        ;;
    esac
  done

  [ -n "$net_name" ] || die "$(msg "必须指定 --name <网络名称>" "--name <network_name> is required")"
  [ -n "$net_secret" ] || die "$(msg "必须指定 --secret <网络密钥>" "--secret <network_secret> is required")"

  local IFS=','
  local peers_csv="${peers_list[*]-}"
  local subnets_csv="${subnets_list[*]-}"
  unset IFS

  write_toml_config \
    "$net_name" \
    "$net_secret" \
    "$dhcp_mode" \
    "$ipv4_cidr" \
    "$node_hostname" \
    "$private_mode" \
    "$latency_first" \
    "$accept_dns" \
    "$peers_csv" \
    "$subnets_csv" \
    "$enable_ipv6" \
    "$default_proto" \
    "$socks5_uri" \
    "$main_port" \
    "$wg_port"

  NODE_MODE="toml"
  save_state

  ok "$(msg "配置文件已生成" "Configuration generated"): ${CONFIG_FILE}"

  if [ "$no_start" -eq 0 ] && [ "${ET_NO_SERVICE_START:-0}" != "1" ]; then
    service_enable
    service_restart
  fi
}

# ------------------------------------------------------------------------------
# Mode 2: ET-Web Managed Client Enrollment (et join-web)
# ------------------------------------------------------------------------------

validate_web_server_target() {
  local val="$1"
  [ -n "$val" ] || return 1
  case "$val" in
    *[[:space:]]*) return 1 ;;
  esac
  return 0
}

join_web_interactive() {
  if [ ! -x "$CORE_BIN" ] && [ "${ET_SKIP_BINARY_INSTALL:-0}" != "1" ]; then
    info "$(msg "未检测到 EasyTier 核心组件，先自动为您安装..." "EasyTier core not found; installing automatically...")"
    install_easytier_core ""
  fi

  load_state
  printf '\n%s=== %s ===%s\n' "$C_BOLD" "$(msg "接入 ET-Web 集中管控面板 (受管客户端模式)" "Join ET-Web Console (Managed Client Mode)")" "$C_RESET"
  printf '%s\n\n' "$(msg "示例格式: tcp://et4.example.com:22020/你的用户名 或 udp://IP:22020/用户名" "Example: tcp://et4.example.com:22020/username or udp://IP:22020/username")"

  local srv_uri=""
  while true; do
    srv_uri="$(prompt_line "$(msg "1. ET-Web 配置服务器地址" "1. ET-Web config server URI")" "$WEB_CONFIG_SERVER")"
    if validate_web_server_target "$srv_uri"; then
      break
    fi
    warn "$(msg "地址不能为空且不能包含空格" "Server URI cannot be empty or contain spaces")"
  done

  local node_host
  node_host="$(prompt_line "$(msg "2. 自定义主机名 (留空自动使用系统主机名)" "2. Custom hostname (leave empty to use system hostname)")" "$WEB_NODE_HOSTNAME")"

  NODE_MODE="web"
  WEB_CONFIG_SERVER="$srv_uri"
  WEB_NODE_HOSTNAME="$node_host"
  save_state

  mkdir -p "$NODE_STATE_DIR"
  ok "$(msg "已切换为 ET-Web 受管模式" "Switched to ET-Web managed mode"): ${WEB_CONFIG_SERVER}"

  if [ "${ET_NO_SERVICE_START:-0}" != "1" ]; then
    service_enable
    service_restart
  fi
}

join_web_cli() {
  load_state
  local srv_uri=""
  local node_host=""
  local no_start=0

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --server|-w)
        [ "$#" -ge 2 ] || die "--server requires a value"
        srv_uri="$2"
        shift 2
        ;;
      --hostname)
        [ "$#" -ge 2 ] || die "--hostname requires a value"
        node_host="$2"
        shift 2
        ;;
      --no-start)
        no_start=1
        shift
        ;;
      *)
        die "Unknown join-web argument: $1"
        ;;
    esac
  done

  if ! validate_web_server_target "$srv_uri"; then
    die "$(msg "必须指定有效的 --server <URI>" "Valid --server <URI> is required")"
  fi

  NODE_MODE="web"
  WEB_CONFIG_SERVER="$srv_uri"
  WEB_NODE_HOSTNAME="$node_host"
  save_state
  mkdir -p "$NODE_STATE_DIR"

  ok "$(msg "已配置 ET-Web 受管客户端" "Configured ET-Web managed client"): ${WEB_CONFIG_SERVER}"

  if [ "$no_start" -eq 0 ] && [ "${ET_NO_SERVICE_START:-0}" != "1" ]; then
    service_enable
    service_restart
  fi
}

# ------------------------------------------------------------------------------
# Self-Hosted ET-Web Server Setup & Management (et web)
# ------------------------------------------------------------------------------

setup_web_server_interactive() {
  if [ ! -x "$WEB_EMBED_BIN" ] && [ "${ET_SKIP_BINARY_INSTALL:-0}" != "1" ]; then
    info "$(msg "未检测到 easytier-web-embed，正在自动安装..." "easytier-web-embed not found; installing...")"
    install_easytier_core ""
  fi

  load_web_state
  printf '\n%s=== %s ===%s\n' "$C_BOLD" "$(msg "部署私有 ET-Web 总控面板服务 (easytier-web-embed)" "Deploy Self-Hosted ET-Web Console (easytier-web-embed)")" "$C_RESET"

  local api_port="$WEB_API_PORT"
  while true; do
    local raw_api
    raw_api="$(prompt_line "$(msg "1. 网页控制台与 API 端口 (TCP)" "1. Web Dashboard & API HTTP port (TCP)")" "$WEB_API_PORT")"
    if validate_port "$raw_api"; then
      api_port="$raw_api"
      break
    fi
    warn "$(msg "请输入 1-65535 有效端口" "Enter a valid port 1-65535")"
  done

  local cfg_port="$WEB_CFG_PORT"
  while true; do
    local raw_cfg
    raw_cfg="$(prompt_line "$(msg "2. 客户端配置同步端口 (IPv4+IPv6 双栈)" "2. Client config sync port (IPv4+IPv6 dual-stack)")" "$WEB_CFG_PORT")"
    if validate_port "$raw_cfg"; then
      cfg_port="$raw_cfg"
      break
    fi
    warn "$(msg "请输入 1-65535 有效端口" "Enter a valid port 1-65535")"
  done

  local cfg_proto="$WEB_CFG_PROTO"
  while true; do
    local raw_p
    raw_p="$(prompt_line "$(msg "3. 配置同步协议 (tcp/udp/ws，跨境推荐 tcp)" "3. Config sync protocol (tcp/udp/ws; tcp recommended across WAN)")" "tcp")"
    if cfg_proto="$(validate_web_cfg_protocol "$raw_p")"; then
      break
    fi
    warn "$(msg "仅支持 tcp, udp 或 ws" "Supported: tcp, udp, ws")"
  done

  local pub_host
  pub_host="$(prompt_line "$(msg "4. 公网域名或 IP (可选，用于面板生成接入命令)" "4. Public domain or IP (optional, shown in enrollment hints)")" "$WEB_PUBLIC_HOST")"

  local disable_reg="false"
  if prompt_yes_no "$(msg "5. 是否禁止新用户注册 (首次部署选 n 先注册管理员，之后运行 et web lock)" "5. Disable new user sign-ups? (Choose n first to register admin, then run 'et web lock')")" "n"; then
    disable_reg="true"
  fi

  WEB_API_PORT="$api_port"
  WEB_CFG_PORT="$cfg_port"
  WEB_CFG_PROTO="$cfg_proto"
  WEB_PUBLIC_HOST="$pub_host"
  WEB_DISABLE_REG="$disable_reg"
  save_web_state

  if [ "${ET_NO_SERVICE_START:-0}" != "1" ]; then
    web_service_start
  fi

  local display_host="${WEB_PUBLIC_HOST:-<SERVER_IP>}"
  printf '\n%s------------------------------------------------------------%s\n' "$C_GREEN" "$C_RESET"
  printf '  Web UI  : http://%s:%s\n' "$display_host" "$WEB_API_PORT"
  printf '  Lock    : sudo et web lock\n'
  printf '  Enroll  : sudo et join-web --server "%s://%s:%s/<USERNAME>"\n' "$WEB_CFG_PROTO" "$display_host" "$WEB_CFG_PORT"
  printf '%s------------------------------------------------------------%s\n' "$C_GREEN" "$C_RESET"
}

setup_web_server_cli() {
  load_web_state
  local no_start=0

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --api-port)
        [ "$#" -ge 2 ] || die "--api-port requires a value"
        validate_port "$2" || die "Invalid API port: $2"
        WEB_API_PORT="$2"
        shift 2
        ;;
      --config-port)
        [ "$#" -ge 2 ] || die "--config-port requires a value"
        validate_port "$2" || die "Invalid config port: $2"
        WEB_CFG_PORT="$2"
        shift 2
        ;;
      --protocol)
        [ "$#" -ge 2 ] || die "--protocol requires a value"
        WEB_CFG_PROTO="$(validate_web_cfg_protocol "$2")" || die "Invalid protocol (udp/tcp/ws): $2"
        shift 2
        ;;
      --public-host)
        [ "$#" -ge 2 ] || die "--public-host requires a value"
        WEB_PUBLIC_HOST="$2"
        shift 2
        ;;
      --disable-registration)
        WEB_DISABLE_REG="true"
        shift
        ;;
      --allow-registration)
        WEB_DISABLE_REG="false"
        shift
        ;;
      --no-start)
        no_start=1
        shift
        ;;
      *)
        die "Unknown web setup argument: $1"
        ;;
    esac
  done

  save_web_state
  ok "$(msg "ET-Web 配置已保存" "ET-Web configuration saved"): ${WEB_ENV_FILE}"

  if [ "$no_start" -eq 0 ] && [ "${ET_NO_SERVICE_START:-0}" != "1" ]; then
    web_service_start
  fi
}

manage_web_cli() {
  local sub="${1:-status}"
  if [ "$#" -gt 0 ]; then
    shift
  fi

  case "$sub" in
    setup)
      if [ "$#" -eq 0 ]; then
        setup_web_server_interactive
      else
        setup_web_server_cli "$@"
      fi
      ;;
    start)
      web_service_start
      ;;
    stop)
      web_service_stop
      ;;
    restart)
      web_service_stop
      sleep 1
      web_service_start
      ;;
    remove|disable)
      web_service_disable
      ;;
    lock)
      load_web_state
      WEB_DISABLE_REG="true"
      save_web_state
      if is_web_service_running; then
        web_service_start
      fi
      ok "$(msg "已锁定 ET-Web 新用户注册 (--disable-registration)" "Locked ET-Web new user registration (--disable-registration)")"
      ;;
    unlock)
      load_web_state
      WEB_DISABLE_REG="false"
      save_web_state
      if is_web_service_running; then
        web_service_start
      fi
      ok "$(msg "已开放 ET-Web 新用户注册" "Unlocked ET-Web user registration")"
      ;;
    status)
      web_service_status
      ;;
    logs|log)
      web_service_logs "${1:-}"
      ;;
    *)
      die "Usage: et web [setup|start|stop|restart|status|lock|unlock|logs|remove]"
      ;;
  esac
}

# ------------------------------------------------------------------------------
# Private Mesh-Only Dual-Stack SOCKS5 Service (sing-box / xray via et socks5)
# ------------------------------------------------------------------------------

detect_singbox_arch() {
  local raw_arch="${ET_ARCH_OVERRIDE:-$(uname -m 2>/dev/null || echo unknown)}"
  case "$raw_arch" in
    x86_64|amd64)  printf 'amd64' ;;
    aarch64|arm64) printf 'arm64' ;;
    armv7l|armv7)  printf 'armv7' ;;
    *) die "Unsupported CPU architecture for sing-box auto-download: $raw_arch" ;;
  esac
}

find_existing_proxy_engine() {
  if [ -n "${ET_SINGBOX_BIN:-}" ] && [ -x "${ET_SINGBOX_BIN}" ]; then
    printf 'sing-box|%s' "$ET_SINGBOX_BIN"
    return 0
  fi

  local p
  for p in \
    "/etc/v2ray-agent/sing-box/sing-box" \
    "${INSTALL_DIR}/bin/sing-box" \
    "$(command -v sing-box 2>/dev/null || true)" \
    "/usr/local/bin/sing-box" \
    "/usr/bin/sing-box" \
    "/opt/homebrew/bin/sing-box"
  do
    if [ -n "$p" ] && [ -x "$p" ]; then
      printf 'sing-box|%s' "$p"
      return 0
    fi
  done

  for p in \
    "/etc/v2ray-agent/xray/xray" \
    "$(command -v xray 2>/dev/null || true)" \
    "/usr/local/bin/xray" \
    "/usr/bin/xray"
  do
    if [ -n "$p" ] && [ -x "$p" ]; then
      printf 'xray|%s' "$p"
      return 0
    fi
  done

  return 1
}

install_singbox_binary() {
  ensure_dependencies
  command -v tar >/dev/null 2>&1 || die "tar is required to extract sing-box"

  local sb_os="linux"
  if [ "$OS_TYPE" = "macos" ]; then
    sb_os="darwin"
  fi
  local sb_arch
  sb_arch="$(detect_singbox_arch)"

  info "$(msg "未检测到现成 sing-box/xray，正在下载官方高性能 sing-box 内核..." "No local sing-box/xray found; downloading official sing-box engine...")"

  local tag=""
  tag="$(curl -fsSL --connect-timeout 10 "https://api.github.com/repos/SagerNet/sing-box/releases/latest" 2>/dev/null \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    | head -n 1 || true)"

  if [ -z "$tag" ]; then
    local eff_url
    eff_url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' --connect-timeout 10 "$(build_download_url "https://github.com/SagerNet/sing-box/releases/latest")" 2>/dev/null || true)"
    case "$eff_url" in
      */releases/tag/*)
        tag="${eff_url##*/releases/tag/}"
        tag="${tag%%\?*}"
        tag="${tag%/}"
        ;;
    esac
  fi
  [ -n "$tag" ] || die "$(msg "无法获取 sing-box 最新版本号" "Failed to query latest sing-box release")"

  local ver_num="${tag#v}"
  local tarball="sing-box-${ver_num}-${sb_os}-${sb_arch}.tar.gz"
  local dl_url
  dl_url="$(build_download_url "https://github.com/SagerNet/sing-box/releases/download/${tag}/${tarball}")"

  local tmp_dir
  tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/et-singbox.XXXXXX")"
  if ! http_get_file "$dl_url" "${tmp_dir}/${tarball}"; then
    rm -rf "$tmp_dir"
    die "$(msg "下载 sing-box 失败" "Failed to download sing-box"): ${dl_url}"
  fi

  tar -xzf "${tmp_dir}/${tarball}" -C "$tmp_dir"
  local found_sb
  found_sb="$(find "$tmp_dir" -type f -name 'sing-box' | head -n 1 || true)"
  if [ -z "$found_sb" ]; then
    rm -rf "$tmp_dir"
    die "Archive missing sing-box binary"
  fi

  mkdir -p "${INSTALL_DIR}/bin"
  install -m 0755 "$found_sb" "${INSTALL_DIR}/bin/sing-box"
  rm -rf "$tmp_dir"
  ok "sing-box ${tag} -> ${INSTALL_DIR}/bin/sing-box"
}

resolve_or_install_socks5_engine() {
  local found=""
  if found="$(find_existing_proxy_engine)"; then
    printf '%s' "$found"
    return 0
  fi
  install_singbox_binary >&2
  found="$(find_existing_proxy_engine)" || die "Failed to locate installed sing-box"
  printf '%s' "$found"
}

get_socks5_engine_pair() {
  local found=""
  if found="$(find_existing_proxy_engine)"; then
    printf '%s' "$found"
    return 0
  fi
  printf 'sing-box|%s/bin/sing-box' "$INSTALL_DIR"
}

write_socks5_engine_config() {
  local engine_type="$1"
  mkdir -p "$CONF_DIR"
  local old_umask
  old_umask="$(umask)"
  umask 077

  if [ "$engine_type" = "xray" ]; then
    {
      cat <<EOF
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "listen": "${SOCKS5_BIND_IP}",
      "port": ${SOCKS5_PORT},
      "protocol": "socks",
      "settings": {
        "auth": "noauth",
        "udp": true
      }
EOF
      if [ -n "$SOCKS5_TS_IP" ] && [ "$SOCKS5_TS_IP" != "$SOCKS5_BIND_IP" ]; then
        cat <<EOF
    },
    {
      "listen": "${SOCKS5_TS_IP}",
      "port": ${SOCKS5_PORT},
      "protocol": "socks",
      "settings": {
        "auth": "noauth",
        "udp": true
      }
EOF
      fi
      cat <<EOF
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "settings": {
        "domainStrategy": "AsIs"
      }
    }
  ]
}
EOF
    } > "$SOCKS5_JSON_FILE"
  else
    {
      cat <<EOF
{
  "log": {
    "level": "warn"
  },
  "inbounds": [
    {
      "type": "mixed",
      "tag": "et-socks-in",
      "listen": "${SOCKS5_BIND_IP}",
      "listen_port": ${SOCKS5_PORT}
EOF
      if [ -n "$SOCKS5_TS_IP" ] && [ "$SOCKS5_TS_IP" != "$SOCKS5_BIND_IP" ]; then
        cat <<EOF
    },
    {
      "type": "mixed",
      "tag": "ts-socks-in",
      "listen": "${SOCKS5_TS_IP}",
      "listen_port": ${SOCKS5_PORT}
EOF
      fi
      cat <<EOF
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ]
}
EOF
    } > "$SOCKS5_JSON_FILE"
  fi

  umask "$old_umask"
  chmod 0600 "$SOCKS5_JSON_FILE"
}

detect_tailscale_ip() {
  if [ -n "${ET_TAILSCALE_IP_OVERRIDE:-}" ]; then
    if [ "${ET_TAILSCALE_IP_OVERRIDE}" = "none" ]; then
      return 0
    fi
    printf '%s' "$ET_TAILSCALE_IP_OVERRIDE"
    return 0
  fi

  local ts_ip=""
  if command -v tailscale >/dev/null 2>&1; then
    ts_ip="$(tailscale ip -4 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
  fi
  if [ -z "$ts_ip" ] && command -v ip >/dev/null 2>&1; then
    ts_ip="$(ip -4 -o addr show dev tailscale0 2>/dev/null | awk '{sub(/\/.*/, "", $4); print $4; exit}' || true)"
  fi
  if [ -n "$ts_ip" ] && validate_ipv4_cidr "${ts_ip}/32" >/dev/null 2>&1; then
    printf '%s' "$ts_ip"
  fi
}

detect_mesh_vip() {
  local detected=""
  if [ -x "$CLI_BIN" ]; then
    detected="$("$CLI_BIN" node 2>/dev/null | awk -F'|' '
      /Virtual IP/ {
        val = $3
        gsub(/[[:space:]]/, "", val)
        sub(/\/.*/, "", val)
        if (val ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
          print val
          exit
        }
      }
    ' || true)"
  fi

  if [ -z "$detected" ]; then
    local cfg_ip
    cfg_ip="$(read_config_field "ipv4")"
    cfg_ip="${cfg_ip%%/*}"
    if [ -n "$cfg_ip" ] && validate_ipv4_cidr "${cfg_ip}/24" >/dev/null 2>&1; then
      detected="$cfg_ip"
    fi
  fi

  printf '%s' "$detected"
}

enable_nonlocal_bind_sysctl() {
  [ "$OS_TYPE" = "linux" ] || return 0
  local sysctl_dir="${ET_ROOT_PREFIX}/etc/sysctl.d"
  mkdir -p "$sysctl_dir"
  printf 'net.ipv4.ip_nonlocal_bind = 1\n' > "${sysctl_dir}/99-et-socks5.conf"
  if [ -z "$ET_ROOT_PREFIX" ] && command -v sysctl >/dev/null 2>&1; then
    sysctl -w net.ipv4.ip_nonlocal_bind=1 >/dev/null 2>&1 || true
  fi
}

build_socks5_exec_args() {
  local engine_type="$1"
  if [ "$engine_type" = "xray" ]; then
    printf -- 'run -config %s' "$SOCKS5_JSON_FILE"
  else
    printf -- 'run -c %s' "$SOCKS5_JSON_FILE"
  fi
}

render_socks5_systemd_unit() {
  load_socks5_state
  local pair engine_type engine_bin exec_args
  pair="$(get_socks5_engine_pair)"
  engine_type="${pair%%|*}"
  engine_bin="${pair#*|}"
  exec_args="$(build_socks5_exec_args "$engine_type")"

  cat <<EOF
[Unit]
Description=EasyTier Mesh-Only High-Speed Dual-Stack Proxy (${engine_type} on ${SOCKS5_BIND_IP}:${SOCKS5_PORT})
After=network-online.target easytier.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=${engine_bin} ${exec_args}
Restart=always
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
}

render_socks5_openrc_script() {
  load_socks5_state
  local pair engine_type engine_bin exec_args
  pair="$(get_socks5_engine_pair)"
  engine_type="${pair%%|*}"
  engine_bin="${pair#*|}"
  exec_args="$(build_socks5_exec_args "$engine_type")"

  cat <<EOF
#!/sbin/openrc-run

name="et-socks5"
description="EasyTier Mesh-Only High-Speed Dual-Stack Proxy (${engine_type})"
supervisor="supervise-daemon"
command="${engine_bin}"
command_args="${exec_args}"
respawn_delay=3
respawn_max=0
output_log="${LOG_DIR}/et-socks5.out.log"
error_log="${LOG_DIR}/et-socks5.err.log"

depend() {
    need net
    after easytier
}

start_pre() {
    checkpath --directory --mode 0755 "${LOG_DIR}"
}
EOF
}

render_socks5_launchd_plist() {
  load_socks5_state
  local pair engine_type engine_bin esc_bin esc_cfg esc_log cfg_flag
  pair="$(get_socks5_engine_pair)"
  engine_type="${pair%%|*}"
  engine_bin="${pair#*|}"
  if [ "$engine_type" = "xray" ]; then
    cfg_flag="-config"
  else
    cfg_flag="-c"
  fi
  esc_bin="$(xml_escape "$engine_bin")"
  esc_cfg="$(xml_escape "$SOCKS5_JSON_FILE")"
  esc_log="$(xml_escape "$LOG_DIR")"

  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LAUNCHD_SOCKS5_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${esc_bin}</string>
    <string>run</string>
    <string>${cfg_flag}</string>
    <string>${esc_cfg}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${esc_log}/et-socks5.out.log</string>
  <key>StandardErrorPath</key>
  <string>${esc_log}/et-socks5.err.log</string>
</dict>
</plist>
EOF
}

install_socks5_service_definition() {
  local init_sys
  init_sys="$(detect_init_system)"
  mkdir -p "$LOG_DIR" "$CONF_DIR"
  enable_nonlocal_bind_sysctl

  case "$init_sys" in
    systemd)
      mkdir -p "$(dirname "$SYSTEMD_SOCKS5_UNIT")"
      render_socks5_systemd_unit > "$SYSTEMD_SOCKS5_UNIT"
      chmod 0644 "$SYSTEMD_SOCKS5_UNIT"
      systemctl daemon-reload
      ;;
    openrc)
      mkdir -p "$(dirname "$OPENRC_SOCKS5_INIT")"
      render_socks5_openrc_script > "$OPENRC_SOCKS5_INIT"
      chmod 0755 "$OPENRC_SOCKS5_INIT"
      ;;
    launchd)
      mkdir -p "$(dirname "$LAUNCHD_SOCKS5_PLIST")"
      render_socks5_launchd_plist > "$LAUNCHD_SOCKS5_PLIST"
      chmod 0644 "$LAUNCHD_SOCKS5_PLIST"
      chown root:wheel "$LAUNCHD_SOCKS5_PLIST" 2>/dev/null || true
      ;;
    *)
      die "$(msg "未检测到受支持的服务管理器" "No supported service manager found")"
      ;;
  esac
}

is_socks5_service_running() {
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl is-active --quiet et-socks5 2>/dev/null
      ;;
    openrc)
      rc-service et-socks5 status >/dev/null 2>&1
      ;;
    launchd)
      launchctl print "system/${LAUNCHD_SOCKS5_LABEL}" 2>/dev/null | grep -q 'state = running'
      ;;
    *)
      return 1
      ;;
  esac
}

check_builtin_socks5_conflict() {
  local port="$1"
  if [ -z "$ET_ROOT_PREFIX" ] && command -v ss >/dev/null 2>&1; then
    if ss -tlnp 2>/dev/null | grep -E "(0\\.0\\.0\\.0|\\*):${port}[[:space:]]" | grep -q "easytier"; then
      die "$(msg "端口 ${port} 正被 EasyTier 内置公网 SOCKS5 占用！请先在 ET-Web 面板清空该节点的内置 SOCKS5 端口保存，或使用 --port 7891 指定其他端口" "Port ${port} is currently bound on 0.0.0.0 by EasyTier built-in SOCKS5! Clear the built-in SOCKS5 port in ET-Web first, or pass --port 7891")"
    fi
  fi
}

socks5_service_start() {
  load_socks5_state
  [ -n "$SOCKS5_BIND_IP" ] || die "$(msg "尚未配置 SOCKS5 绑定虚拟 IP，请先运行 'et socks5'" "SOCKS5 bind IP not configured; run 'et socks5' first")"

  local pair engine_type engine_bin
  pair="$(resolve_or_install_socks5_engine)"
  engine_type="${pair%%|*}"
  engine_bin="${pair#*|}"
  SOCKS5_ENGINE="$engine_type"
  save_socks5_state

  check_builtin_socks5_conflict "$SOCKS5_PORT"
  write_socks5_engine_config "$engine_type"
  install_socks5_service_definition

  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl enable et-socks5 >/dev/null 2>&1 || true
      systemctl restart et-socks5
      ;;
    openrc)
      rc-update add et-socks5 default >/dev/null 2>&1 || true
      rc-service et-socks5 restart 2>/dev/null || rc-service et-socks5 start
      ;;
    launchd)
      launchctl bootout "system/${LAUNCHD_SOCKS5_LABEL}" >/dev/null 2>&1 || true
      if ! launchctl bootstrap system "$LAUNCHD_SOCKS5_PLIST" >/dev/null 2>&1; then
        launchctl load -w "$LAUNCHD_SOCKS5_PLIST"
      fi
      launchctl kickstart -k "system/${LAUNCHD_SOCKS5_LABEL}" >/dev/null 2>&1 || true
      ;;
    *)
      die "$(msg "当前系统不支持服务管理" "Service management unsupported")"
      ;;
  esac
  if [ -n "$SOCKS5_TS_IP" ]; then
    ok "$(msg "高速双栈代理已启动 (EasyTier + Tailscale 双内网绑定)" "High-speed dual-stack proxy started (EasyTier + Tailscale)") [${engine_type}] -> ${SOCKS5_BIND_IP}:${SOCKS5_PORT} & ${SOCKS5_TS_IP}:${SOCKS5_PORT}"
  else
    ok "$(msg "高速双栈代理已启动" "High-speed dual-stack proxy started") [${engine_type}: ${engine_bin}] -> socks5://${SOCKS5_BIND_IP}:${SOCKS5_PORT}"
  fi
}

socks5_service_stop() {
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl stop et-socks5 2>/dev/null || true
      ;;
    openrc)
      rc-service et-socks5 stop 2>/dev/null || true
      ;;
    launchd)
      if ! launchctl bootout "system/${LAUNCHD_SOCKS5_LABEL}" >/dev/null 2>&1; then
        launchctl unload "$LAUNCHD_SOCKS5_PLIST" >/dev/null 2>&1 || true
      fi
      ;;
  esac
  ok "$(msg "内网双栈 SOCKS5 服务已停止" "Mesh-only SOCKS5 service stopped")"
}

socks5_service_disable() {
  socks5_service_stop
  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl disable et-socks5 >/dev/null 2>&1 || true
      rm -f "$SYSTEMD_SOCKS5_UNIT"
      systemctl daemon-reload 2>/dev/null || true
      ;;
    openrc)
      rc-update del et-socks5 default >/dev/null 2>&1 || true
      rm -f "$OPENRC_SOCKS5_INIT"
      ;;
    launchd)
      rm -f "$LAUNCHD_SOCKS5_PLIST"
      ;;
  esac
  rm -f "$SOCKS5_ENV_FILE" "$SOCKS5_JSON_FILE" "${ET_ROOT_PREFIX}/etc/sysctl.d/99-et-socks5.conf"
  ok "$(msg "已彻底关闭并移除内网 SOCKS5 服务" "Removed mesh-only SOCKS5 service")"
}

socks5_service_status() {
  load_socks5_state
  local init_sys
  init_sys="$(detect_init_system)"
  printf '%s=== %s (%s) ===%s\n' "$C_BOLD" "$(msg "内网专属高速双栈代理状态" "Mesh-Only High-Speed Dual-Stack Proxy Status")" "$init_sys" "$C_RESET"
  printf '  %-18s : %s:%s\n' "$(msg "EasyTier 监听地址" "EasyTier Bind")" "${SOCKS5_BIND_IP:-$(msg "未配置" "unconfigured")}" "$SOCKS5_PORT"
  if [ -n "$SOCKS5_TS_IP" ]; then
    printf '  %-18s : %s:%s\n' "$(msg "Tailscale 监听地址" "Tailscale Bind")" "$SOCKS5_TS_IP" "$SOCKS5_PORT"
  fi
  printf '  %-18s : %s (Happy Eyeballs Auto IPv4/IPv6)\n\n' "$(msg "转发内核引擎" "Proxy Engine")" "${SOCKS5_ENGINE:-auto}"
  case "$init_sys" in
    systemd)
      systemctl --no-pager -l status et-socks5 || true
      ;;
    openrc)
      rc-service et-socks5 status || true
      ;;
    launchd)
      if [ -f "$LAUNCHD_SOCKS5_PLIST" ]; then
        launchctl print "system/${LAUNCHD_SOCKS5_LABEL}" 2>/dev/null | head -n 25 || echo "$(msg "服务未加载" "Service not loaded")"
      else
        echo "$(msg "服务未注册" "Service not registered")"
      fi
      ;;
  esac
}

setup_socks5_auto_or_cli() {
  load_socks5_state
  local req_ip=""
  local req_port="${SOCKS5_PORT:-7890}"
  local no_start=0

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --bind|-i)
        [ "$#" -ge 2 ] || die "--bind requires an IPv4 address"
        req_ip="${2%%/*}"
        validate_ipv4_cidr "${req_ip}/24" >/dev/null || die "Invalid bind IPv4: $2"
        shift 2
        ;;
      --port|-p)
        [ "$#" -ge 2 ] || die "--port requires a port number"
        validate_port "$2" || die "Invalid port: $2"
        req_port="$2"
        shift 2
        ;;
      --no-start)
        no_start=1
        shift
        ;;
      *)
        die "Unknown socks5 argument: $1"
        ;;
    esac
  done

  if [ -z "$req_ip" ]; then
    req_ip="$(detect_mesh_vip)"
  fi
  if [ -z "$req_ip" ] && [ -n "$SOCKS5_BIND_IP" ]; then
    req_ip="$SOCKS5_BIND_IP"
  fi
  if [ -z "$req_ip" ]; then
    die "$(msg "未能自动识别本机 EasyTier 虚拟 IP（请确认本机已加入网络并分配了虚拟 IP，或使用 --bind 192.168.240.x 手动指定）" "Could not auto-detect EasyTier virtual IPv4; ensure node has joined a network, or specify --bind 192.168.x.x")"
  fi

  local pair engine_type ts_ip
  pair="$(get_socks5_engine_pair)"
  engine_type="${pair%%|*}"
  ts_ip="$(detect_tailscale_ip)"

  SOCKS5_BIND_IP="$req_ip"
  SOCKS5_TS_IP="$ts_ip"
  SOCKS5_PORT="$req_port"
  SOCKS5_ENGINE="$engine_type"
  save_socks5_state
  write_socks5_engine_config "$engine_type"

  if [ -n "$SOCKS5_TS_IP" ]; then
    ok "$(msg "已生成 EasyTier + Tailscale 双内网代理配置" "Generated EasyTier + Tailscale dual-mesh config"): ${SOCKS5_BIND_IP}:${SOCKS5_PORT} + ${SOCKS5_TS_IP}:${SOCKS5_PORT} (${engine_type})"
  else
    ok "$(msg "已生成内网高速双栈代理配置" "Generated mesh-only high-speed dual-stack config"): ${SOCKS5_BIND_IP}:${SOCKS5_PORT} (${engine_type}, Happy Eyeballs Auto)"
  fi

  if [ "$no_start" -eq 0 ] && [ "${ET_NO_SERVICE_START:-0}" != "1" ]; then
    socks5_service_start
  fi
}

setup_socks5_interactive() {
  load_socks5_state
  local auto_vip
  auto_vip="$(detect_mesh_vip)"
  local default_vip="${auto_vip:-${SOCKS5_BIND_IP:-}}"

  printf '\n%s=== %s ===%s\n' "$C_BOLD" "$(msg "配置内网专属高速双栈代理 (sing-box / xray)" "Configure Mesh-Only High-Speed Dual-Stack Proxy (sing-box / xray)")" "$C_RESET"
  printf '%s\n\n' "$(msg "说明: 自动复用机器上的 sing-box/xray 高性能内核，仅绑内网虚拟 IP (公网扫不到)，自带 Happy Eyeballs 自动双栈竞速！" "Uses high-speed sing-box/xray engine bound strictly to mesh VIP with automatic Happy Eyeballs IPv4/IPv6 selection!")"

  local bind_ip=""
  while true; do
    local raw_vip
    raw_vip="$(prompt_line "$(msg "1. 绑定的本机虚拟内网 IPv4" "1. Local EasyTier virtual IPv4 to bind")" "$default_vip")"
    raw_vip="${raw_vip%%/*}"
    if [ -n "$raw_vip" ] && validate_ipv4_cidr "${raw_vip}/24" >/dev/null 2>&1; then
      bind_ip="$raw_vip"
      break
    fi
    warn "$(msg "请输入有效的虚拟内网 IPv4，如 192.168.240.200" "Enter a valid virtual IPv4, e.g. 192.168.240.200")"
  done

  local port="$SOCKS5_PORT"
  while true; do
    local raw_p
    raw_p="$(prompt_line "$(msg "2. 代理监听端口 (SOCKS5 + HTTP 混合端口，请先清空面板同名内置端口)" "2. Listen port (Mixed SOCKS5 + HTTP; clear built-in panel SOCKS5 first)")" "$SOCKS5_PORT")"
    if validate_port "$raw_p"; then
      port="$raw_p"
      break
    fi
    warn "$(msg "请输入 1-65535 有效端口" "Enter a valid port 1-65535")"
  done

  setup_socks5_auto_or_cli --bind "$bind_ip" --port "$port"
}

manage_socks5_cli() {
  if [ "$#" -eq 0 ]; then
    setup_socks5_auto_or_cli
    return 0
  fi

  case "$1" in
    on|setup)
      shift
      setup_socks5_auto_or_cli "$@"
      ;;
    --*)
      setup_socks5_auto_or_cli "$@"
      ;;
    wizard|interactive)
      setup_socks5_interactive
      ;;
    start)
      socks5_service_start
      ;;
    stop)
      socks5_service_stop
      ;;
    restart)
      socks5_service_stop
      sleep 1
      socks5_service_start
      ;;
    off|remove|disable)
      socks5_service_disable
      ;;
    status)
      socks5_service_status
      ;;
    *)
      die "Usage: et socks5 [on|off|status|start|stop|restart|--port <PORT>|--bind <VIP>]"
      ;;
  esac
}

# ------------------------------------------------------------------------------
# Legacy Migration, Language Switcher, Inspection, Proxy & Uninstall
# ------------------------------------------------------------------------------

migrate_legacy_installation() {
  printf '\n%s=== %s ===%s\n' "$C_BOLD" "$(msg "旧版第三方脚本检测与平滑迁移清理" "Legacy Installation Audit & Cleanup")" "$C_RESET"
  mkdir -p "$CONF_DIR"

  local found_legacy=0
  local candidate
  for candidate in \
    "${ET_ROOT_PREFIX}/opt/easytier/config/config.toml" \
    "${ET_ROOT_PREFIX}/etc/easytier/easytier.toml" \
    "${ET_ROOT_PREFIX}/usr/local/etc/easytier.toml"
  do
    if [ -f "$candidate" ]; then
      found_legacy=1
      local backup_dest="${CONF_DIR}/legacy-imported.toml"
      cp -p "$candidate" "$backup_dest"
      chmod 0600 "$backup_dest" 2>/dev/null || true
      ok "$(msg "已备份旧配置文件" "Backed up legacy config") ${candidate} -> ${backup_dest}"
      if [ ! -f "$CONFIG_FILE" ]; then
        cp -p "$candidate" "$CONFIG_FILE"
        chmod 0600 "$CONFIG_FILE" 2>/dev/null || true
        ok "$(msg "已迁移旧配置至标准路径" "Migrated config to"): ${CONFIG_FILE}"
      fi
    fi
  done

  if [ -f "${SBIN_DIR}/easytier.sh" ]; then
    found_legacy=1
    rm -f "${SBIN_DIR}/easytier.sh"
    ok "$(msg "已移除旧版第三方脚本" "Removed legacy script"): ${SBIN_DIR}/easytier.sh"
  fi

  if [ -f "${ET_ROOT_PREFIX}/Library/LaunchDaemons/com.easytier.core.plist" ] \
    || [ -f "${ET_ROOT_PREFIX}/Library/LaunchDaemons/com.easytier.service.plist" ] \
    || [ -d "${ET_ROOT_PREFIX}/etc/systemd/system/easytier.service.d" ]
  then
    found_legacy=1
    cleanup_conflicting_legacy_daemons
  fi

  if [ -f "${BIN_DIR}/et" ]; then
    local target_link
    target_link="$(readlink "${BIN_DIR}/et" 2>/dev/null || true)"
    if [ -n "$target_link" ] && [ "$target_link" != "$MANAGER_INSTALL_PATH" ]; then
      found_legacy=1
      ln -sfn "$MANAGER_INSTALL_PATH" "${BIN_DIR}/et"
      ln -sfn "$MANAGER_INSTALL_PATH" "${BIN_DIR}/ET"
      ok "$(msg "已修复 et / ET 快捷链接指向" "Updated et / ET symlinks")"
    fi
  fi

  if [ "$found_legacy" -eq 0 ]; then
    info "$(msg "未检测到冲突的旧版残留，环境干净" "No conflicting legacy installation detected")"
  else
    ok "$(msg "旧环境平滑清理完成" "Legacy cleanup completed")"
  fi
}

configure_language() {
  load_state
  local req="${1:-}"
  req="$(printf '%s' "$req" | tr '[:upper:]' '[:lower:]')"

  case "$req" in
    zh|cn|chinese)
      SAVED_UI_LANG="zh"
      refresh_ui_lang
      save_state
      ok "界面语言已切换为: 简体中文 (zh)"
      ;;
    en|english)
      SAVED_UI_LANG="en"
      refresh_ui_lang
      save_state
      ok "Interface language set to: English (en)"
      ;;
    auto)
      SAVED_UI_LANG=""
      refresh_ui_lang
      save_state
      ok "$(msg "已恢复自动识别系统语言 (当前: 中文)" "Restored automatic system language detection (current: English)")"
      ;;
    "")
      if [ "$UI_LANG" = "zh" ]; then
        SAVED_UI_LANG="en"
      else
        SAVED_UI_LANG="zh"
      fi
      refresh_ui_lang
      save_state
      ok "$(msg "界面语言已切换为: 简体中文" "Interface language switched to: English")"
      ;;
    *)
      die "Usage: et lang [zh|en|auto]"
      ;;
  esac
}

run_cli_query() {
  local subcmd="$1"
  [ -x "$CLI_BIN" ] || die "$(msg "尚未安装 easytier-cli，请先执行 'et install'" "easytier-cli not installed; run 'et install' first")"
  "$CLI_BIN" "$subcmd"
}

inspect_network_all() {
  [ -x "$CLI_BIN" ] || {
    warn "$(msg "尚未安装 easytier-cli" "easytier-cli is not installed")"
    return 1
  }
  printf '\n%s--- %s (node) ---%s\n' "$C_BOLD" "$(msg "本机节点信息" "Local Node Info")" "$C_RESET"
  "$CLI_BIN" node || warn "$(msg "无法连接本机 EasyTier RPC，请确认服务已启动" "Cannot connect to local EasyTier RPC; ensure node service is running")"
  printf '\n%s--- %s (peer) ---%s\n' "$C_BOLD" "$(msg "对等节点与活跃隧道类型" "Connected Peers & Tunnels")" "$C_RESET"
  "$CLI_BIN" peer || true
  printf '\n%s--- %s (route) ---%s\n' "$C_BOLD" "$(msg "路由表与子网代理" "Routes & Subnet Proxies")" "$C_RESET"
  "$CLI_BIN" route || true
}

manage_config() {
  local action="${1:-show}"
  case "$action" in
    path)
      printf '%s\n' "$CONFIG_FILE"
      ;;
    show)
      if [ ! -f "$CONFIG_FILE" ]; then
        warn "$(msg "本地 TOML 配置文件不存在" "Local TOML config does not exist"): ${CONFIG_FILE}"
        return 1
      fi
      printf '%s# %s%s\n' "$C_DIM" "$CONFIG_FILE" "$C_RESET"
      cat "$CONFIG_FILE"
      ;;
    edit)
      ensure_root config edit
      mkdir -p "$CONF_DIR"
      local editor="${EDITOR:-}"
      if [ -z "$editor" ]; then
        if command -v nano >/dev/null 2>&1; then
          editor="nano"
        else
          editor="vi"
        fi
      fi
      "$editor" "$CONFIG_FILE"
      chmod 0600 "$CONFIG_FILE" 2>/dev/null || true
      if is_service_running && prompt_yes_no "$(msg "配置已保存，是否立即重启节点服务？" "Config saved. Restart node service now?")" "y"; then
        service_restart
      fi
      ;;
    *)
      die "Usage: et config [show|edit|path]"
      ;;
  esac
}

configure_proxy() {
  load_state
  local arg="${1:-}"
  if [ "$arg" = "--clear" ]; then
    GH_PROXY=""
    save_state
    ok "$(msg "已清除 GitHub 加速代理（恢复直连）" "Cleared GitHub mirror (direct connection restored)")"
    return 0
  elif [ -n "$arg" ]; then
    GH_PROXY="${arg%/}"
    save_state
    ok "$(msg "GitHub 加速代理已设置为" "GitHub mirror set to"): ${GH_PROXY}"
    return 0
  fi

  printf '\n%s=== %s ===%s\n' "$C_BOLD" "$(msg "GitHub 下载加速代理设置" "GitHub Download Mirror Settings")" "$C_RESET"
  printf '%s: %s\n' "$(msg "当前代理前缀" "Current prefix")" "${GH_PROXY:-$(msg "未设置 (官方直连)" "Not set (direct)")}"
  local new_proxy
  new_proxy="$(prompt_line "$(msg "输入代理前缀 (如 https://ghfast.top，输入 none 清除)" "Enter mirror prefix (e.g. https://ghfast.top, or 'none' to clear)")" "${GH_PROXY:-}")"
  if [ "$new_proxy" = "none" ] || [ -z "$new_proxy" ]; then
    GH_PROXY=""
    save_state
    ok "$(msg "已恢复官方直连" "Restored direct GitHub connection")"
  else
    GH_PROXY="${new_proxy%/}"
    save_state
    ok "$(msg "已保存代理前缀" "Saved mirror prefix"): ${GH_PROXY}"
  fi
}

self_update_manager() {
  ensure_dependencies
  load_state
  local ts url api_url tmp_script
  ts="$(date +%s 2>/dev/null || echo 1)"
  url="$(build_download_url "${MANAGER_RAW_URL}?t=${ts}")"
  api_url="https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/contents/easytier-manager.sh?ref=${REPO_BRANCH}"
  tmp_script="$(mktemp "${TMPDIR:-/tmp}/et-manager.XXXXXX")"

  info "$(msg "正在拉取最新管理脚本" "Fetching latest manager script"): ${url}"
  if ! http_get_file "$url" "$tmp_script"; then
    if [ -z "$GH_PROXY" ]; then
      info "$(msg "尝试通过 GitHub API 备用通道拉取..." "Trying GitHub API raw fallback...")"
      if ! curl -fsSL --connect-timeout 15 --retry 2 -H "Accept: application/vnd.github.raw" "$api_url" -o "$tmp_script"; then
        rm -f "$tmp_script"
        die "$(msg "下载最新管理脚本失败" "Failed to download latest manager script")"
      fi
    else
      rm -f "$tmp_script"
      die "$(msg "下载最新管理脚本失败" "Failed to download latest manager script")"
    fi
  fi

  if [ ! -s "$tmp_script" ] || ! bash -n "$tmp_script" 2>/dev/null; then
    rm -f "$tmp_script"
    die "$(msg "脚本语法校验未通过，已中止更新" "Downloaded script failed syntax validation; aborted")"
  fi

  mkdir -p "$SBIN_DIR" "$BIN_DIR"
  install -m 0755 "$tmp_script" "$MANAGER_INSTALL_PATH"
  ln -sfn "$MANAGER_INSTALL_PATH" "${BIN_DIR}/et"
  ln -sfn "$MANAGER_INSTALL_PATH" "${BIN_DIR}/ET"
  rm -f "$tmp_script"

  local new_ver
  new_ver="$(sed -n 's/^MANAGER_VERSION="\([^"]*\)".*/\1/p' "$MANAGER_INSTALL_PATH" | head -n 1 || true)"
  ok "$(msg "et 管理脚本已更新至最新版本" "et manager updated to the latest version") (v${new_ver:-latest})"
}

uninstall_all() {
  local skip_confirm="${1:-}"
  if [ "$skip_confirm" != "--yes" ] && [ "$skip_confirm" != "-y" ]; then
    if ! prompt_yes_no "$(msg "确认彻底卸载 EasyTier 节点、ET-Web 服务、配置与 et 快捷命令吗？" "Completely uninstall EasyTier node, ET-Web service, configs, and 'et' command?")" "n"; then
      info "$(msg "已取消卸载" "Uninstall cancelled")"
      return 0
    fi
  fi

  info "$(msg "正在停止并移除系统服务..." "Stopping and removing system services...")"
  service_stop || true
  service_disable || true
  web_service_disable || true
  socks5_service_disable || true
  cleanup_conflicting_legacy_daemons || true

  rm -f \
    "$SYSTEMD_CORE_UNIT" "$OPENRC_CORE_INIT" "$LAUNCHD_CORE_PLIST" \
    "$SYSTEMD_WEB_UNIT" "$OPENRC_WEB_INIT" "$LAUNCHD_WEB_PLIST" \
    "$SYSTEMD_SOCKS5_UNIT" "$OPENRC_SOCKS5_INIT" "$LAUNCHD_SOCKS5_PLIST"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload 2>/dev/null || true
  fi

  info "$(msg "正在清理程序与配置目录..." "Removing binaries and configuration directories...")"
  rm -rf "$INSTALL_DIR" "$CONF_DIR" "$LOG_DIR"
  rm -f \
    "${BIN_DIR}/easytier-core" \
    "${BIN_DIR}/easytier-cli" \
    "${BIN_DIR}/easytier-web-embed" \
    "${BIN_DIR}/et" \
    "${BIN_DIR}/ET" \
    "$MANAGER_INSTALL_PATH" \
    "${SBIN_DIR}/easytier.sh"

  ok "$(msg "EasyTier 与 et 管理工具已彻底卸载干净" "EasyTier and 'et' manager completely uninstalled")"
}

# ------------------------------------------------------------------------------
# Interactive TUI Menus (Bilingual zh / en)
# ------------------------------------------------------------------------------

service_submenu() {
  while true; do
    printf '\n%s=== %s ===%s\n' "$C_BOLD" "$(msg "节点服务管理子菜单 (easytier)" "Node Service Control (easytier)")" "$C_RESET"
    printf '  1) %s\n' "$(msg "启动节点服务 (start)" "Start service")"
    printf '  2) %s\n' "$(msg "停止节点服务 (stop)" "Stop service")"
    printf '  3) %s\n' "$(msg "重启节点服务 (restart)" "Restart service")"
    printf '  4) %s\n' "$(msg "查看详细状态 (status)" "Service status")"
    printf '  5) %s\n' "$(msg "开启开机自启 (enable)" "Enable autostart on boot")"
    printf '  6) %s\n' "$(msg "取消开机自启 (disable)" "Disable autostart")"
    printf '  7) %s\n' "$(msg "查看节点日志 (logs)" "View service logs")"
    printf '  0) %s\n' "$(msg "返回主菜单" "Back to main menu")"
    local sub_choice
    sub_choice="$(prompt_line "$(msg "请选择操作" "Select action")" "0")"
    case "$sub_choice" in
      1) service_start ;;
      2) service_stop ;;
      3) service_restart ;;
      4) service_status ;;
      5) service_enable ;;
      6) service_disable ;;
      7) service_logs "" || true ;;
      0) break ;;
      *) warn "$(msg "无效选项" "Invalid option"): $sub_choice" ;;
    esac
  done
}

web_submenu() {
  while true; do
    load_web_state
    local web_badge
    if is_web_service_running; then
      web_badge="${C_GREEN}$(msg "运行中" "Running") (HTTP :${WEB_API_PORT} / ${WEB_CFG_PROTO} :${WEB_CFG_PORT})${C_RESET}"
    else
      web_badge="${C_DIM}$(msg "未运行" "Stopped")${C_RESET}"
    fi

    printf '\n%s=== %s ===%s\n' "$C_BOLD" "$(msg "自建 ET-Web 私有总控面板管理" "Self-Hosted ET-Web Console Management")" "$C_RESET"
    printf '  %s: %s  |  %s: %s\n' "$(msg "当前状态" "Status")" "$web_badge" "$(msg "禁止注册" "Lock Reg")" "$WEB_DISABLE_REG"
    printf '%s------------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '  1) %s\n' "$(msg "部署 / 修改私有 ET-Web 面板配置并启动" "Configure & start self-hosted ET-Web console")"
    printf '  2) %s\n' "$(msg "启动面板服务 (start)" "Start ET-Web service")"
    printf '  3) %s\n' "$(msg "停止面板服务 (stop)" "Stop ET-Web service")"
    printf '  4) %s\n' "$(msg "重启面板服务 (restart)" "Restart ET-Web service")"
    printf '  5) %s\n' "$(msg "锁定新用户注册 (lock - 注册完管理员后推荐开启)" "Lock new user registration (recommended after setup)")"
    printf '  6) %s\n' "$(msg "开放新用户注册 (unlock)" "Unlock new user registration")"
    printf '  7) %s\n' "$(msg "查看面板服务状态与数据库路径" "View ET-Web status & SQLite DB path")"
    printf '  8) %s\n' "$(msg "查看面板日志" "View ET-Web logs")"
    printf '  9) %s\n' "$(msg "移除面板后台服务 (保留数据库)" "Remove ET-Web service (keep database)")"
    printf '  0) %s\n' "$(msg "返回主菜单" "Back to main menu")"
    local w_choice
    w_choice="$(prompt_line "$(msg "请选择操作" "Select action")" "0")"
    case "$w_choice" in
      1) setup_web_server_interactive; pause_enter ;;
      2) web_service_start ;;
      3) web_service_stop ;;
      4) web_service_stop; sleep 1; web_service_start ;;
      5) manage_web_cli lock ;;
      6) manage_web_cli unlock ;;
      7) web_service_status; pause_enter ;;
      8) web_service_logs "" || true; pause_enter ;;
      9) web_service_disable ;;
      0) break ;;
      *) warn "$(msg "无效选项" "Invalid option"): $w_choice" ;;
    esac
  done
}

socks5_submenu() {
  while true; do
    load_socks5_state
    local s5_badge
    if is_socks5_service_running; then
      s5_badge="${C_GREEN}$(msg "运行中" "Running") (${SOCKS5_BIND_IP}:${SOCKS5_PORT} | ${SOCKS5_ENGINE:-sing-box} Auto Dual-Stack)${C_RESET}"
    else
      s5_badge="${C_DIM}$(msg "未启用" "Inactive")${C_RESET}"
    fi

    printf '\n%s=== %s ===%s\n' "$C_BOLD" "$(msg "内网专属高速双栈代理管理 (sing-box / xray)" "Mesh-Only High-Speed Dual-Stack Proxy (sing-box / xray)")" "$C_RESET"
    printf '  %s: %s\n' "$(msg "当前状态" "Status")" "$s5_badge"
    printf '%s------------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '  1) %s\n' "$(msg "一键自动识别本机虚拟 IP 并启用 7890 高速双栈代理 (推荐)" "One-click auto-detect virtual IP & enable port 7890 (Recommended)")"
    printf '  2) %s\n' "$(msg "自定义绑定虚拟 IP 与监听端口" "Custom virtual IP & port setup")"
    printf '  3) %s\n' "$(msg "重启代理服务 (restart)" "Restart proxy service")"
    printf '  4) %s\n' "$(msg "查看代理服务状态 (status)" "Check proxy service status")"
    printf '  5) %s\n' "$(msg "关闭并移除代理服务 (off)" "Stop & remove proxy service")"
    printf '  0) %s\n' "$(msg "返回主菜单" "Back to main menu")"
    local s_choice
    s_choice="$(prompt_line "$(msg "请选择操作" "Select action")" "0")"
    case "$s_choice" in
      1) setup_socks5_auto_or_cli; pause_enter ;;
      2) setup_socks5_interactive; pause_enter ;;
      3) socks5_service_stop; sleep 1; socks5_service_start ;;
      4) socks5_service_status; pause_enter ;;
      5) socks5_service_disable ;;
      0) break ;;
      *) warn "$(msg "无效选项" "Invalid option"): $s_choice" ;;
    esac
  done
}

render_dashboard_header() {
  load_state
  load_web_state
  load_socks5_state
  local init_sys ver net_desc run_badge boot_badge web_badge s5_badge
  init_sys="$(detect_init_system)"
  ver="$(get_installed_version)"

  if [ "$NODE_MODE" = "web" ]; then
    net_desc="ET-Web (${WEB_CONFIG_SERVER:-$(msg "未设置" "unset")})"
  else
    local net_name
    net_name="$(read_config_field "network_name")"
    net_desc="TOML (${net_name:-$(msg "未配置" "unconfigured")})"
  fi

  if is_service_running; then
    run_badge="${C_GREEN}$(msg "运行中" "Running")${C_RESET}"
  else
    run_badge="${C_YELLOW}$(msg "未运行" "Stopped")${C_RESET}"
  fi

  if is_service_enabled; then
    boot_badge="${C_GREEN}$(msg "已自启" "Autostart")${C_RESET}"
  else
    boot_badge="${C_DIM}$(msg "未自启" "Manual")${C_RESET}"
  fi

  if is_web_service_running; then
    web_badge="${C_GREEN}$(msg "运行中" "Running") (HTTP:${WEB_API_PORT} / ${WEB_CFG_PROTO}:${WEB_CFG_PORT})${C_RESET}"
  else
    web_badge="${C_DIM}$(msg "未启用" "Inactive")${C_RESET}"
  fi

  if is_socks5_service_running; then
    s5_badge="${C_GREEN}$(msg "运行中" "Running") (${SOCKS5_BIND_IP}:${SOCKS5_PORT} $(msg "双栈" "Dual-Stack"))${C_RESET}"
  else
    s5_badge="${C_DIM}$(msg "未启用" "Inactive")${C_RESET}"
  fi

  printf '\n%s============================================================%s\n' "$C_CYAN" "$C_RESET"
  printf '  %s%s (et v%s)%s\n' "$C_BOLD" "$(msg "EasyTier 全栈管理控制台" "EasyTier Fleet & Node Manager")" "$MANAGER_VERSION" "$C_RESET"
  printf '  Repo: https://github.com/%s/%s\n' "$REPO_OWNER" "$REPO_NAME"
  printf '%s------------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
  printf '  %-10s : %s / %s (%s) [Lang: %s]\n' "$(msg "系统平台" "Platform")" "$OS_TYPE" "$(detect_arch)" "$init_sys" "$UI_LANG"
  printf '  %-10s : %s\n' "$(msg "核心版本" "Version")" "$ver"
  printf '  %-10s : %s (%s) | %s\n' "$(msg "节点服务" "Node Svc")" "$run_badge" "$boot_badge" "$net_desc"
  printf '  %-10s : %s\n' "$(msg "Web 面板" "ET-Web")" "$web_badge"
  printf '  %-10s : %s\n' "$(msg "内网代理" "SOCKS5")" "$s5_badge"
  printf '%s============================================================%s\n' "$C_CYAN" "$C_RESET"
}

interactive_menu() {
  ensure_root menu
  while true; do
    render_dashboard_header
    printf '  1) %s\n' "$(msg "安装 / 更新 EasyTier 官方核心与 Web 组件" "Install / Upgrade Official EasyTier Core & Web")"
    printf '  2) %s\n' "$(msg "向导配置组网 [本地多隧道模式: TCP/UDP/WS/WSS/WG 双栈]" "Setup Network Wizard [Local Multi-Tunnel TOML]")"
    printf '  3) %s\n' "$(msg "接入 ET-Web 面板 [受管客户端模式: 多机集中管理]" "Join ET-Web Console [Managed Client Mode]")"
    printf '  4) %s\n' "$(msg "自建 ET-Web 私有总控面板管理 [主力公网 VPS 专用]" "Self-Hosted ET-Web Server Management [Hub VPS]")"
    printf '  5) %s\n' "$(msg "内网高速混合代理 (et socks5) [sing-box / xray 仅绑虚拟 IP 双栈]" "High-Speed Mesh Proxy (et socks5) [sing-box / xray VIP Dual-Stack]")"
    printf '  6) %s\n' "$(msg "节点服务控制 (启动 / 停止 / 重启 / 自启 / 日志)" "Node Service Control (Start / Stop / Restart / Logs)")"
    printf '  7) %s\n' "$(msg "查看实时组网状态 (本机信息 / 对端隧道 / 路由表)" "Inspect Live Mesh Status (Node / Peers / Routes)")"
    printf '  8) %s\n' "$(msg "查看或手动编辑本地 config.toml" "View or Edit Local config.toml")"
    printf '  9) %s\n' "$(msg "旧版脚本环境检测与平滑迁移清理" "Legacy Script Audit & Clean Migration")"
    printf ' 10) %s\n' "$(msg "设置 GitHub 下载加速代理" "Configure GitHub Download Mirror")"
    printf ' 11) %s\n' "$(msg "更新 et 管理脚本自身" "Self-Update 'et' Manager Script")"
    printf ' 12) %s\n' "$(msg "切换语言 / Switch Language (中文 <-> English)" "Switch Language / 切换语言 (English <-> 中文)")"
    printf ' 13) %s\n' "$(msg "彻底卸载 EasyTier" "Complete Uninstall")"
    printf '  0) %s\n' "$(msg "退出" "Exit")"
    printf '%s------------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    local choice
    choice="$(prompt_line "$(msg "请输入编号 [0-13]" "Select option [0-13]")" "")"
    case "$choice" in
      1)
        if prompt_yes_no "$(msg "是否安装最新正式版 Stable？(选 n 则安装最新每日开发版 Nightly)" "Install latest Stable release? (Choose n for latest Nightly build)")" "y"; then
          install_easytier_core ""
        else
          install_easytier_core "nightly"
        fi
        pause_enter
        ;;
      2)
        setup_interactive
        pause_enter
        ;;
      3)
        join_web_interactive
        pause_enter
        ;;
      4)
        web_submenu
        ;;
      5)
        socks5_submenu
        ;;
      6)
        service_submenu
        ;;
      7)
        inspect_network_all || true
        pause_enter
        ;;
      8)
        if prompt_yes_no "$(msg "是否使用编辑器修改 config.toml？(选 n 则仅预览内容)" "Open config.toml in editor? (Choose n to preview only)")" "n"; then
          manage_config edit || true
        else
          manage_config show || true
          pause_enter
        fi
        ;;
      9)
        migrate_legacy_installation
        pause_enter
        ;;
      10)
        configure_proxy ""
        pause_enter
        ;;
      11)
        self_update_manager
        pause_enter
        ;;
      12|l|L)
        configure_language ""
        ;;
      13)
        uninstall_all ""
        exit 0
        ;;
      0|q|exit)
        exit 0
        ;;
      *)
        warn "$(msg "请输入 0 到 13 之间的有效编号" "Please enter a valid number between 0 and 13")"
        ;;
    esac
  done
}

# ------------------------------------------------------------------------------
# CLI Help & Entrypoint Dispatcher
# ------------------------------------------------------------------------------

print_help() {
  if [ "$UI_LANG" = "zh" ]; then
    cat <<EOF
EasyTier Manager (et) v${MANAGER_VERSION}
全协议双栈组网 (TCP/UDP/WS/WSS/WG) 与私有 ET-Web 集群管理工具 (Linux & macOS)

用法:
  et                              启动交互式全栈管理控制台
  et install [--version vX.Y.Z | --nightly]
                                  安装或升级官方最新正式版或 Nightly 开发版（含 SHA-256 校验）
  et setup [选项]                 生成本地多隧道 config.toml 并启动服务
      --name <NET> --secret <SEC> 指定网络名称与密钥（非交互模式必填）
      --dhcp | --ipv4 <IP/CIDR> | --no-ipv4
      --ipv6 | --no-ipv6          开启（默认）或关闭 IPv6 全协议双栈监听
      --protocol <PROTO>          默认优先隧道: udp, tcp, ws, wss, wg, quic
      --socks5 <PORT|URI>         开启内置 SOCKS5 代理（如 7890）
      --port <PORT>               主监听起始端口（默认 11010）
      --wg-port <PORT>            WireGuard (wg://) 端口（默认 11013）
      --hostname <NAME>           节点主机名
      --peer <URI>                对端地址（可多次指定）
      --subnet <CIDR>             子网代理 CIDR（可多次指定）
      --private-mode | --latency-first | --accept-dns | --no-start
  et join-web --server <URI> [--hostname <NAME>] [--no-start]
                                  一键接入自建或官方 ET-Web 集中管理面板
  et web [setup|start|stop|restart|status|lock|unlock|logs|remove]
                                  部署与管理自建私有 easytier-web-embed 总控台
  et socks5 [on|off|status|restart|--port 7890|--bind <VIP>|--prefer-ipv6]
                                  一键开启仅绑定虚拟内网 IP 的安全双栈 (IPv4+IPv6) SOCKS5 代理
  et start | stop | restart       启动 / 停止 / 重启节点服务
  et enable | disable | status    开启自启 / 取消自启 / 查看状态
  et peers | routes | node        查看对等节点与隧道 / 路由表 / 本机信息
  et config [show|edit|path]      查看 / 编辑 / 输出配置文件路径
  et logs [-f]                    查看运行日志
  et migrate                      检测并平滑迁移旧版脚本残留
  et proxy [<URL>|--clear]        设置或清除 GitHub 下载加速镜像
  et lang [zh|en|auto]            切换中文 / 英文界面或恢复自动识别
  et self-update                  在线更新 et 管理脚本自身
  et uninstall [--yes]            彻底卸载所有组件与配置
  et version | help               查看版本或帮助信息
EOF
  else
    cat <<EOF
EasyTier Manager (et) v${MANAGER_VERSION}
Full Dual-Stack Multi-Tunnel (TCP/UDP/WS/WSS/WG) & Self-Hosted ET-Web Manager

Usage:
  et                              Launch interactive management console
  et install [--version vX.Y.Z | --nightly]
                                  Install/upgrade Stable or Nightly core, cli & web-embed (SHA-256 verified)
  et setup [options]              Configure local multi-tunnel config.toml & start service
      --name <NET> --secret <SEC> Network name and secret (required in CLI mode)
      --dhcp | --ipv4 <IP/CIDR> | --no-ipv4
      --ipv6 | --no-ipv6          Enable (default) or disable IPv6 dual-stack listeners
      --protocol <PROTO>          Default protocol: udp, tcp, ws, wss, wg, quic
      --socks5 <PORT|URI>         Enable built-in SOCKS5 proxy (e.g. 7890)
      --port <PORT>               Base listen port (default 11010)
      --wg-port <PORT>            WireGuard (wg://) port (default 11013)
      --hostname <NAME>           Custom node hostname
      --peer <URI>                Add peer URI (repeatable, e.g. wss://host:11012)
      --subnet <CIDR>             Add subnet proxy CIDR (repeatable)
      --private-mode | --latency-first | --accept-dns | --no-start
  et join-web --server <URI> [--hostname <NAME>] [--no-start]
                                  Enroll node into self-hosted or official ET-Web console
  et web [setup|start|stop|restart|status|lock|unlock|logs|remove]
                                  Deploy & manage self-hosted easytier-web-embed server
  et socks5 [on|off|status|restart|--port 7890|--bind <VIP>|--prefer-ipv6]
                                  One-click mesh-only dual-stack (IPv4+IPv6) SOCKS5 proxy
  et start | stop | restart       Start / stop / restart node service
  et enable | disable | status    Enable autostart / disable / check status
  et peers | routes | node        Inspect peers & active tunnels / routes / local node
  et config [show|edit|path]      Show / edit / print local config.toml path
  et logs [-f]                    View node logs (-f to follow)
  et migrate                      Audit & clean up legacy third-party installations
  et proxy [<URL>|--clear]        Set or clear GitHub download mirror prefix
  et lang [zh|en|auto]            Switch UI language (Chinese / English / Auto)
  et self-update                  Update 'et' manager script from GitHub
  et uninstall [--yes]            Completely uninstall services, binaries, and configs
  et version | help               Show version or help message
EOF
  fi
}

main() {
  # Support global --lang <zh|en> prefix flag
  if [ "${1:-}" = "--lang" ]; then
    [ "$#" -ge 2 ] || die "--lang requires zh or en"
    ET_LANG="$2"
    refresh_ui_lang
    shift 2
  fi

  local cmd="${1:-menu}"
  if [ "$#" -gt 0 ]; then
    shift
  fi

  case "$cmd" in
    menu)
      interactive_menu
      ;;
    install|upgrade|update)
      ensure_root "$cmd" "$@"
      local req_ver=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --nightly)
            req_ver="nightly"
            shift
            ;;
          --version|-v)
            [ "$#" -ge 2 ] || die "--version requires a value"
            req_ver="$2"
            shift 2
            ;;
          --proxy)
            [ "$#" -ge 2 ] || die "--proxy requires a URL"
            GH_PROXY="$2"
            save_state
            shift 2
            ;;
          *)
            die "Unknown argument: $1"
            ;;
        esac
      done
      install_easytier_core "$req_ver"
      ;;
    setup)
      ensure_root setup "$@"
      if [ "$#" -eq 0 ]; then
        setup_interactive
      else
        setup_cli "$@"
      fi
      ;;
    join-web)
      ensure_root join-web "$@"
      if [ "$#" -eq 0 ]; then
        join_web_interactive
      else
        join_web_cli "$@"
      fi
      ;;
    web)
      ensure_root web "$@"
      manage_web_cli "$@"
      ;;
    socks5)
      ensure_root socks5 "$@"
      manage_socks5_cli "$@"
      ;;
    migrate)
      ensure_root migrate
      migrate_legacy_installation
      ;;
    lang|language)
      ensure_root lang "$@"
      configure_language "${1:-}"
      ;;
    start)
      ensure_root start
      service_start
      ;;
    stop)
      ensure_root stop
      service_stop
      ;;
    restart)
      ensure_root restart
      service_restart
      ;;
    enable)
      ensure_root enable
      service_enable
      ;;
    disable)
      ensure_root disable
      service_disable
      ;;
    status)
      service_status
      ;;
    peers|peer)
      ensure_root peers
      run_cli_query peer
      ;;
    routes|route)
      ensure_root routes
      run_cli_query route
      ;;
    node)
      ensure_root node
      run_cli_query node
      ;;
    config)
      manage_config "${1:-show}"
      ;;
    logs|log)
      ensure_root logs "$@"
      service_logs "${1:-}"
      ;;
    proxy)
      ensure_root proxy "$@"
      configure_proxy "${1:-}"
      ;;
    self-update)
      ensure_root self-update
      self_update_manager
      ;;
    uninstall|remove)
      ensure_root uninstall "$@"
      uninstall_all "${1:-}"
      ;;
    render-service)
      case "${1:-}" in
        systemd)        render_systemd_unit ;;
        openrc)         render_openrc_script ;;
        launchd)        render_launchd_plist ;;
        web-systemd)    render_web_systemd_unit ;;
        web-openrc)     render_web_openrc_script ;;
        web-launchd)    render_web_launchd_plist ;;
        socks5-systemd) render_socks5_systemd_unit ;;
        socks5-openrc)  render_socks5_openrc_script ;;
        socks5-launchd) render_socks5_launchd_plist ;;
        *)              die "Usage: et render-service <systemd|openrc|launchd|web-*|socks5-*>" ;;
      esac
      ;;
    resolve-asset)
      resolve_asset_name "${1:-v2.7.2}"
      printf '\n'
      ;;
    verify-checksum)
      [ "$#" -eq 3 ] || die "Usage: et verify-checksum <archive> <asset_name> <sums_file>"
      verify_asset_checksum "$1" "$2" "$3"
      ;;
    version|-v|--version)
      printf 'easytier-manager  : v%s (lang=%s)\n' "$MANAGER_VERSION" "$UI_LANG"
      printf 'easytier-core     : %s\n' "$(get_installed_version)"
      if [ -x "$WEB_EMBED_BIN" ]; then
        printf 'easytier-web-embed: installed\n'
      else
        printf 'easytier-web-embed: not installed\n'
      fi
      ;;
    help|-h|--help)
      print_help
      ;;
    *)
      err "$(msg "未知子命令" "Unknown command"): ${cmd}"
      print_help
      exit 1
      ;;
  esac
}

main "$@"
