#!/usr/bin/env bash
# ==============================================================================
# EasyTier Manager (et)
# Clean-room cross-platform installer and service manager for EasyTier
# Platforms: Linux (systemd, Alpine OpenRC) and macOS (launchd)
# Repository: https://github.com/jimzeng99-cyber/easytier-installer
# License: MIT
# ==============================================================================

set -euo pipefail

MANAGER_VERSION="1.1.0"
REPO_OWNER="jimzeng99-cyber"
REPO_NAME="easytier-installer"
REPO_BRANCH="main"
MANAGER_RAW_URL="https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}/easytier-manager.sh"

UPSTREAM_REPO="EasyTier/EasyTier"
DEFAULT_PUBLIC_PEER="tcp://public.easytier.top:11010"
LAUNCHD_LABEL="io.easytier.core"

# Allow root prefix override for isolated testing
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

CONFIG_FILE="${CONF_DIR}/config.toml"
STATE_FILE="${CONF_DIR}/manager.env"
CORE_BIN="${INSTALL_DIR}/bin/easytier-core"
CLI_BIN="${INSTALL_DIR}/bin/easytier-cli"
MANAGER_INSTALL_PATH="${SBIN_DIR}/easytier-manager.sh"

SYSTEMD_UNIT_PATH="${ET_ROOT_PREFIX}/etc/systemd/system/easytier.service"
OPENRC_INIT_PATH="${ET_ROOT_PREFIX}/etc/init.d/easytier"
LAUNCHD_PLIST_PATH="${ET_ROOT_PREFIX}/Library/LaunchDaemons/${LAUNCHD_LABEL}.plist"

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
# Logging & Input Helpers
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
    printf '%s [留空保持现有密钥]: ' "$prompt_text" >&2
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
  printf '\n按回车键返回主菜单...' >&2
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
      info "需要管理员权限，正在通过 sudo 重新执行..."
      exec sudo -E bash "$0" "$@"
    fi
    die "请使用 root 权限运行，例如: sudo et $*"
  fi
}

# ------------------------------------------------------------------------------
# State & Mirror Configuration
# ------------------------------------------------------------------------------

GH_PROXY="${GH_PROXY:-}"

load_state() {
  if [ -f "$STATE_FILE" ]; then
    # Parse only known KEY="VALUE" lines safely without arbitrary code execution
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
          esac
          ;;
      esac
    done < "$STATE_FILE"
  fi
}

save_state() {
  mkdir -p "$CONF_DIR"
  local clean_proxy="${GH_PROXY%/}"
  cat > "$STATE_FILE" <<EOF
# EasyTier Manager settings
GH_PROXY="${clean_proxy}"
EOF
  chmod 0644 "$STATE_FILE"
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
        *) die "不支持的 macOS 架构: $raw_arch" ;;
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
        *) die "不支持的 Linux 架构: $raw_arch" ;;
      esac
      ;;
    *)
      die "不支持的操作系统: $OS_TYPE（仅支持 Linux 与 macOS）"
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

  info "正在安装缺失的基础依赖: ${missing[*]}"
  if [ "$OS_TYPE" = "macos" ]; then
    die "缺少依赖工具: ${missing[*]}，请先安装 Xcode Command Line Tools 或 Homebrew"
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
    die "无法自动安装依赖 (${missing[*]})，请手动安装后重试"
  fi
}

http_get_file() {
  local url="$1"
  local dest="$2"
  curl -fL --connect-timeout 15 --retry 2 -sS "$url" -o "$dest"
}

fetch_latest_version() {
  local tag=""
  local api_url="https://api.github.com/repos/${UPSTREAM_REPO}/releases/latest"

  # Primary method: GitHub Releases API
  tag="$(curl -fsSL --connect-timeout 10 "$api_url" 2>/dev/null \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    | head -n 1 || true)"

  # Fallback method: GitHub latest redirect header (avoids API rate limit)
  if [ -z "$tag" ]; then
    local latest_url
    latest_url="$(build_download_url "https://github.com/${UPSTREAM_REPO}/releases/latest")"
    local effective_url
    effective_url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' --connect-timeout 10 "$latest_url" 2>/dev/null || true)"
    case "$effective_url" in
      */releases/tag/*)
        tag="${effective_url##*/releases/tag/}"
        tag="${tag%%\?*}"
        tag="${tag%/}"
        ;;
    esac
  fi

  [ -n "$tag" ] || die "无法获取 EasyTier 最新版本号，请检查网络或配置 GitHub 加速代理 (et proxy)"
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
    die "未找到 sha256sum / shasum / openssl，无法校验文件完整性"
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
    warn "SHA256SUMS 中未找到 ${asset_name} 条目，跳过哈希匹配"
    return 0
  fi

  local actual
  actual="$(compute_sha256 "$archive_file" | tr '[:upper:]' '[:lower:]')"

  if [ "$actual" != "$expected" ]; then
    err "SHA-256 校验失败！"
    err "期望值: $expected"
    err "实际值: $actual"
    return 1
  fi

  ok "SHA-256 完整性校验通过 (${actual:0:16}...)"
  return 0
}

get_installed_version() {
  if [ ! -x "$CORE_BIN" ]; then
    printf '未安装'
    return 0
  fi
  local ver
  ver="$("$CORE_BIN" --version 2>/dev/null | head -n 1 | awk '{print $NF}' || true)"
  if [ -z "$ver" ]; then
    printf '已安装'
  else
    printf '%s' "$ver"
  fi
}

# ------------------------------------------------------------------------------
# Install & Upgrade EasyTier Binaries
# ------------------------------------------------------------------------------

install_easytier_core() {
  local target_version="${1:-}"
  ensure_dependencies
  load_state

  if [ -z "$target_version" ]; then
    info "正在查询 EasyTier 官方最新版本..."
    target_version="$(fetch_latest_version)"
  fi

  case "$target_version" in
    v*) ;;
    *)  target_version="v${target_version}" ;;
  esac

  local asset_name
  asset_name="$(resolve_asset_name "$target_version")"

  local base_release_url="https://github.com/${UPSTREAM_REPO}/releases/download/${target_version}"
  local zip_url sums_url
  zip_url="$(build_download_url "${base_release_url}/${asset_name}")"
  sums_url="$(build_download_url "${base_release_url}/SHA256SUMS")"

  local work_dir
  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/easytier-install.XXXXXX")"

  info "目标版本: ${target_version} (${OS_TYPE}/$(detect_arch))"
  info "下载地址: ${zip_url}"

  if ! http_get_file "$zip_url" "${work_dir}/${asset_name}"; then
    rm -rf "$work_dir"
    die "下载 ${asset_name} 失败，请检查网络连接或使用 'et proxy' 配置加速镜像"
  fi

  if http_get_file "$sums_url" "${work_dir}/SHA256SUMS" 2>/dev/null; then
    if ! verify_asset_checksum "${work_dir}/${asset_name}" "$asset_name" "${work_dir}/SHA256SUMS"; then
      rm -rf "$work_dir"
      exit 1
    fi
  else
    warn "未能下载 SHA256SUMS，跳过远程校验"
  fi

  mkdir -p "${work_dir}/extracted"
  unzip -q "${work_dir}/${asset_name}" -d "${work_dir}/extracted"

  local found_core found_cli
  found_core="$(find "${work_dir}/extracted" -type f -name 'easytier-core' | head -n 1 || true)"
  found_cli="$(find "${work_dir}/extracted" -type f -name 'easytier-cli' | head -n 1 || true)"

  if [ -z "$found_core" ] || [ -z "$found_cli" ]; then
    rm -rf "$work_dir"
    die "压缩包结构异常，未找到 easytier-core 或 easytier-cli"
  fi

  local was_running=0
  if is_service_running; then
    was_running=1
    info "检测到 EasyTier 服务正在运行，升级前先停止服务..."
    service_stop || true
  fi

  mkdir -p "${INSTALL_DIR}/bin" "$BIN_DIR"
  install -m 0755 "$found_core" "$CORE_BIN"
  install -m 0755 "$found_cli" "$CLI_BIN"

  if [ "$OS_TYPE" = "macos" ] && command -v xattr >/dev/null 2>&1; then
    xattr -dr com.apple.quarantine "${INSTALL_DIR}/bin" 2>/dev/null || true
  fi

  ln -sfn "$CORE_BIN" "${BIN_DIR}/easytier-core"
  ln -sfn "$CLI_BIN" "${BIN_DIR}/easytier-cli"

  rm -rf "$work_dir"

  ok "EasyTier ${target_version} 已安装至 ${INSTALL_DIR}/bin"

  if [ "$was_running" -eq 1 ]; then
    info "正在重新启动 EasyTier 服务..."
    service_start
  fi
}

# ------------------------------------------------------------------------------
# TOML Configuration Generation & Validation
# ------------------------------------------------------------------------------

toml_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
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
    udp|tcp|ws|wss|quic|wg|faketcp)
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

  local ws_port=$((main_port + 1))
  local wss_port=$((main_port + 2))
  local wg_port=$((main_port + 3))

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
    printf '# Generated by easytier-manager (et)\n'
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

    printf 'listeners = [\n'
    printf '  "tcp://0.0.0.0:%s",\n' "$main_port"
    printf '  "udp://0.0.0.0:%s",\n' "$main_port"
    printf '  "wg://0.0.0.0:%s",\n' "$wg_port"
    printf '  "ws://0.0.0.0:%s/",\n' "$ws_port"
    printf '  "wss://0.0.0.0:%s/",\n' "$wss_port"
    if [ "$enable_ipv6" = "true" ]; then
      printf '  "tcp://[::]:%s",\n' "$main_port"
      printf '  "udp://[::]:%s",\n' "$main_port"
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
# Service Definition Renderers (systemd / OpenRC / launchd)
# ------------------------------------------------------------------------------

render_systemd_unit() {
  cat <<EOF
[Unit]
Description=EasyTier Decentralized Mesh VPN Service
After=network-online.target syslog.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${CORE_BIN} -c ${CONFIG_FILE}
Restart=always
RestartSec=5
LimitNOFILE=1048576
WorkingDirectory=${CONF_DIR}

[Install]
WantedBy=multi-user.target
EOF
}

render_openrc_script() {
  cat <<EOF
#!/sbin/openrc-run

name="easytier"
description="EasyTier Decentralized Mesh VPN Service"
supervisor="supervise-daemon"
command="${CORE_BIN}"
command_args="-c ${CONFIG_FILE}"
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
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LAUNCHD_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${CORE_BIN}</string>
    <string>-c</string>
    <string>${CONFIG_FILE}</string>
  </array>
  <key>WorkingDirectory</key>
  <string>${CONF_DIR}</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${LOG_DIR}/easytier.out.log</string>
  <key>StandardErrorPath</key>
  <string>${LOG_DIR}/easytier.err.log</string>
</dict>
</plist>
EOF
}

# ------------------------------------------------------------------------------
# Native Service Control
# ------------------------------------------------------------------------------

install_service_definition() {
  local init_sys
  init_sys="$(detect_init_system)"
  mkdir -p "$LOG_DIR"

  case "$init_sys" in
    systemd)
      mkdir -p "$(dirname "$SYSTEMD_UNIT_PATH")"
      render_systemd_unit > "$SYSTEMD_UNIT_PATH"
      chmod 0644 "$SYSTEMD_UNIT_PATH"
      systemctl daemon-reload
      ;;
    openrc)
      mkdir -p "$(dirname "$OPENRC_INIT_PATH")"
      render_openrc_script > "$OPENRC_INIT_PATH"
      chmod 0755 "$OPENRC_INIT_PATH"
      ;;
    launchd)
      mkdir -p "$(dirname "$LAUNCHD_PLIST_PATH")"
      render_launchd_plist > "$LAUNCHD_PLIST_PATH"
      chmod 0644 "$LAUNCHD_PLIST_PATH"
      chown root:wheel "$LAUNCHD_PLIST_PATH" 2>/dev/null || true
      ;;
    *)
      die "未检测到受支持的服务管理器 (systemd / OpenRC / launchd)"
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
      launchctl print "system/${LAUNCHD_LABEL}" 2>/dev/null | grep -q 'state = running'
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
      [ -f "$LAUNCHD_PLIST_PATH" ]
      ;;
    *)
      return 1
      ;;
  esac
}

service_start() {
  [ -x "$CORE_BIN" ] || die "尚未安装 EasyTier 核心二进制，请先执行 'et install'"
  [ -f "$CONFIG_FILE" ] || die "尚未生成组网配置文件 (${CONFIG_FILE})，请先执行 'et setup'"

  install_service_definition

  local init_sys
  init_sys="$(detect_init_system)"
  case "$init_sys" in
    systemd)
      systemctl start easytier
      ;;
    openrc)
      rc-service easytier start
      ;;
    launchd)
      launchctl bootout "system/${LAUNCHD_LABEL}" >/dev/null 2>&1 || true
      if ! launchctl bootstrap system "$LAUNCHD_PLIST_PATH" >/dev/null 2>&1; then
        launchctl load -w "$LAUNCHD_PLIST_PATH"
      fi
      launchctl kickstart -k "system/${LAUNCHD_LABEL}" >/dev/null 2>&1 || true
      ;;
    *)
      die "当前系统不支持服务管理"
      ;;
  esac
  ok "EasyTier 服务已启动"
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
      if ! launchctl bootout "system/${LAUNCHD_LABEL}" >/dev/null 2>&1; then
        launchctl unload "$LAUNCHD_PLIST_PATH" >/dev/null 2>&1 || true
      fi
      ;;
  esac
  ok "EasyTier 服务已停止"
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
      # RunAtLoad is true inside the LaunchDaemon plist
      ;;
  esac
  ok "已开启 EasyTier 开机自启"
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
      launchctl bootout "system/${LAUNCHD_LABEL}" >/dev/null 2>&1 || true
      rm -f "$LAUNCHD_PLIST_PATH"
      ;;
  esac
  ok "已取消 EasyTier 开机自启"
}

service_status() {
  local init_sys
  init_sys="$(detect_init_system)"
  printf '%s=== EasyTier 服务状态 (%s) ===%s\n' "$C_BOLD" "$init_sys" "$C_RESET"
  case "$init_sys" in
    systemd)
      systemctl --no-pager -l status easytier || true
      ;;
    openrc)
      rc-service easytier status || true
      ;;
    launchd)
      if [ -f "$LAUNCHD_PLIST_PATH" ]; then
        launchctl print "system/${LAUNCHD_LABEL}" 2>/dev/null | head -n 35 || echo "服务未加载"
      else
        echo "LaunchDaemon 尚未注册 (${LAUNCHD_PLIST_PATH})"
      fi
      ;;
    *)
      echo "未知服务管理器"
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
      die "当前环境不支持日志查看"
      ;;
  esac
}

# ------------------------------------------------------------------------------
# Setup Wizard & Non-Interactive Setup CLI
# ------------------------------------------------------------------------------

setup_interactive() {
  if [ ! -x "$CORE_BIN" ] && [ "${ET_SKIP_BINARY_INSTALL:-0}" != "1" ]; then
    info "未检测到 EasyTier 核心组件，先自动为您安装..."
    install_easytier_core ""
  fi

  local cur_name cur_secret cur_host
  cur_name="$(read_config_field "network_name")"
  cur_secret="$(read_config_field "network_secret")"
  cur_host="$(read_config_field "hostname")"
  if [ -z "$cur_host" ]; then
    cur_host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo "easytier-node")"
  fi

  printf '\n%s=== EasyTier 组网配置向导 ===%s\n' "$C_BOLD" "$C_RESET"
  printf '提示: 同一虚拟局域网内的所有设备必须使用相同的「网络名称」与「网络密钥」。\n\n'

  local net_name=""
  while [ -z "$net_name" ]; do
    net_name="$(prompt_line "1. 网络名称 (network_name)" "$cur_name")"
    [ -n "$net_name" ] || warn "网络名称不能为空"
  done

  local net_secret=""
  while [ -z "$net_secret" ]; do
    net_secret="$(prompt_secret "2. 网络密钥 (network_secret，建议使用高强度密码)" "$cur_secret")"
    [ -n "$net_secret" ] || warn "网络密钥不能为空"
  done

  local node_hostname
  node_hostname="$(prompt_line "3. 本机节点名称 (hostname)" "$cur_host")"

  local dhcp_mode="true"
  local ipv4_cidr=""
  local raw_ip
  while true; do
    raw_ip="$(prompt_line "4. 虚拟 IPv4 地址 (留空启用 DHCP；输入如 10.144.144.1/24 设静态 IP；输入 none 为纯中继无 IP)" "")"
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
    warn "IPv4 地址格式无效，请输入如 10.144.144.1、10.144.144.1/24 或 none"
  done

  printf '\n对端节点 (Peers) 说明:\n'
  printf '  - 支持 IPv4 或 IPv6 地址，如: tcp://1.2.3.4:11010 或 udp://[2408:xxxx::1]:11010 (多个用逗号分隔)\n'
  printf '  - 若本机就是首台公网/中继节点且无需主动连其他节点，输入: none\n'
  printf '  - 直接回车将默认使用社区公共中继节点 (%s)\n' "$DEFAULT_PUBLIC_PEER"

  local peers_input peers_csv=""
  while true; do
    peers_input="$(prompt_line "5. 对端节点地址" "$DEFAULT_PUBLIC_PEER")"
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
          warn "无效的节点 URI: ${p_item}（需以 tcp://, udp://, ws://, wss://, wg://, quic:// 开头）"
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
    sub_input="$(prompt_line "6. 子网代理 CIDR (可选，多个用逗号分隔，如 192.168.1.0/24，留空不启用)" "")"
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
          warn "无效的子网 CIDR: ${s_item}"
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
    raw_socks5="$(prompt_line "7. SOCKS5 代理监听 (可选，输入端口如 7890 或 socks5://0.0.0.0:7890，留空不启用)" "")"
    if [ -z "$raw_socks5" ] || [ "$raw_socks5" = "none" ]; then
      socks5_uri=""
      break
    fi
    if socks5_uri="$(normalize_socks5_uri "$raw_socks5")"; then
      break
    fi
    warn "SOCKS5 格式无效，请输入 1-65535 端口号或 socks5://IP:PORT"
  done

  local default_proto="udp"
  while true; do
    local raw_proto
    raw_proto="$(prompt_line "8. 默认传输协议 (udp/tcp/ws/wss/quic)" "udp")"
    if default_proto="$(validate_protocol "$raw_proto")"; then
      break
    fi
    warn "协议无效，可选值: udp, tcp, ws, wss, quic, wg"
  done

  local main_port="11010"
  while true; do
    local raw_port
    raw_port="$(prompt_line "9. 主监听起始端口 (TCP/UDP 使用该端口，WS/WSS/WG 顺延 +1/+2/+3)" "11010")"
    if validate_port "$raw_port" && [ "$raw_port" -le 65530 ]; then
      main_port="$raw_port"
      break
    fi
    warn "请输入 1 到 65530 之间的有效端口号"
  done

  local enable_ipv6="true"
  if ! prompt_yes_no "10. 是否开启 IPv6 双栈支持 (监听 [::]:${main_port} 并启用 enable_ipv6)" "y"; then
    enable_ipv6="false"
  fi

  local private_mode="false"
  local default_priv="n"
  if [ "$peers_csv" != "$DEFAULT_PUBLIC_PEER" ]; then
    default_priv="y"
  fi
  if prompt_yes_no "11. 是否开启私有模式 (private_mode，自建节点建议选 y，用公共共享节点请选 n)" "$default_priv"; then
    private_mode="true"
  fi

  local latency_first="true"
  if ! prompt_yes_no "12. 是否开启延迟优先路由 (latency_first)" "y"; then
    latency_first="false"
  fi

  local accept_dns="false"
  if prompt_yes_no "13. 是否启用 Magic DNS (--accept-dns)" "n"; then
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
    "$main_port"

  ok "配置文件已生成: ${CONFIG_FILE} (权限 0600)"

  if [ "${ET_NO_SERVICE_START:-0}" != "1" ]; then
    service_enable
    service_restart
  fi
}

setup_cli() {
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
  local peers_list=()
  local subnets_list=()
  local no_start=0

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die "--name 需要参数"
        net_name="$2"
        shift 2
        ;;
      --secret)
        [ "$#" -ge 2 ] || die "--secret 需要参数"
        net_secret="$2"
        shift 2
        ;;
      --dhcp)
        dhcp_mode="true"
        ipv4_cidr=""
        shift
        ;;
      --ipv4)
        [ "$#" -ge 2 ] || die "--ipv4 需要参数"
        ipv4_cidr="$(validate_ipv4_cidr "$2")" || die "无效的 IPv4/CIDR: $2"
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
        [ "$#" -ge 2 ] || die "--protocol 需要参数"
        default_proto="$(validate_protocol "$2")" || die "无效的传输协议: $2"
        shift 2
        ;;
      --socks5)
        [ "$#" -ge 2 ] || die "--socks5 需要参数"
        socks5_uri="$(normalize_socks5_uri "$2")" || die "无效的 SOCKS5 参数: $2"
        shift 2
        ;;
      --port)
        [ "$#" -ge 2 ] || die "--port 需要参数"
        if ! validate_port "$2" || [ "$2" -gt 65530 ]; then
          die "无效的监听端口: $2"
        fi
        main_port="$2"
        shift 2
        ;;
      --hostname)
        [ "$#" -ge 2 ] || die "--hostname 需要参数"
        node_hostname="$2"
        shift 2
        ;;
      --peer)
        [ "$#" -ge 2 ] || die "--peer 需要参数"
        validate_peer_uri "$2" || die "无效的 Peer URI: $2"
        peers_list+=("$2")
        shift 2
        ;;
      --subnet)
        [ "$#" -ge 2 ] || die "--subnet 需要参数"
        local norm_sub
        norm_sub="$(validate_ipv4_cidr "$2")" || die "无效的子网 CIDR: $2"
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
        die "未知的 setup 参数: $1"
        ;;
    esac
  done

  [ -n "$net_name" ] || die "非交互模式必须指定 --name <网络名称>"
  [ -n "$net_secret" ] || die "非交互模式必须指定 --secret <网络密钥>"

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
    "$main_port"

  ok "配置文件已生成: ${CONFIG_FILE}"

  if [ "$no_start" -eq 0 ] && [ "${ET_NO_SERVICE_START:-0}" != "1" ]; then
    service_enable
    service_restart
  fi
}

# ------------------------------------------------------------------------------
# Network Inspection, Config Management, Proxy & Uninstall
# ------------------------------------------------------------------------------

run_cli_query() {
  local subcmd="$1"
  [ -x "$CLI_BIN" ] || die "尚未安装 easytier-cli，请先执行 'et install'"
  "$CLI_BIN" "$subcmd"
}

inspect_network_all() {
  [ -x "$CLI_BIN" ] || {
    warn "尚未安装 easytier-cli"
    return 1
  }
  printf '\n%s--- 本机节点信息 (node) ---%s\n' "$C_BOLD" "$C_RESET"
  "$CLI_BIN" node || warn "无法连接本机 EasyTier RPC，请确认服务已启动"
  printf '\n%s--- 对等节点列表 (peer) ---%s\n' "$C_BOLD" "$C_RESET"
  "$CLI_BIN" peer || true
  printf '\n%s--- 路由表信息 (route) ---%s\n' "$C_BOLD" "$C_RESET"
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
        warn "配置文件不存在: ${CONFIG_FILE}"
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
      if is_service_running && prompt_yes_no "配置已保存，是否立即重启 EasyTier 服务使新配置生效？" "y"; then
        service_restart
      fi
      ;;
    *)
      die "用法: et config [show|edit|path]"
      ;;
  esac
}

configure_proxy() {
  load_state
  local arg="${1:-}"
  if [ "$arg" = "--clear" ]; then
    GH_PROXY=""
    save_state
    ok "已清除 GitHub 加速代理配置（恢复官方直连）"
    return 0
  elif [ -n "$arg" ]; then
    GH_PROXY="${arg%/}"
    save_state
    ok "GitHub 加速代理已设置为: ${GH_PROXY}"
    return 0
  fi

  printf '\n%s=== GitHub 下载加速代理设置 ===%s\n' "$C_BOLD" "$C_RESET"
  printf '当前代理前缀: %s\n' "${GH_PROXY:-未设置 (直连 GitHub)}"
  printf '示例格式: https://ghfast.top  (输入 none 清除代理并恢复直连)\n\n'
  local new_proxy
  new_proxy="$(prompt_line "请输入代理 URL 前缀" "${GH_PROXY:-}")"
  if [ "$new_proxy" = "none" ] || [ -z "$new_proxy" ]; then
    GH_PROXY=""
    save_state
    ok "已恢复直连 GitHub"
  else
    GH_PROXY="${new_proxy%/}"
    save_state
    ok "已保存代理前缀: ${GH_PROXY}"
  fi
}

self_update_manager() {
  ensure_dependencies
  load_state
  local url
  url="$(build_download_url "$MANAGER_RAW_URL")"
  local tmp_script
  tmp_script="$(mktemp "${TMPDIR:-/tmp}/et-manager.XXXXXX")"

  info "正在从仓库拉取最新管理脚本: ${url}"
  if ! http_get_file "$url" "$tmp_script"; then
    rm -f "$tmp_script"
    die "下载最新管理脚本失败"
  fi

  if [ ! -s "$tmp_script" ] || ! bash -n "$tmp_script" 2>/dev/null; then
    rm -f "$tmp_script"
    die "下载的脚本校验未通过，已中止更新"
  fi

  mkdir -p "$SBIN_DIR" "$BIN_DIR"
  install -m 0755 "$tmp_script" "$MANAGER_INSTALL_PATH"
  ln -sfn "$MANAGER_INSTALL_PATH" "${BIN_DIR}/et"
  ln -sfn "$MANAGER_INSTALL_PATH" "${BIN_DIR}/ET"
  rm -f "$tmp_script"

  ok "et 管理脚本已更新至最新版本"
}

uninstall_all() {
  local skip_confirm="${1:-}"
  if [ "$skip_confirm" != "--yes" ] && [ "$skip_confirm" != "-y" ]; then
    if ! prompt_yes_no "确认彻底卸载 EasyTier 服务、二进制、配置与 et 快捷命令吗？" "n"; then
      info "已取消卸载"
      return 0
    fi
  fi

  info "正在停止并移除系统服务..."
  service_stop || true
  service_disable || true

  rm -f "$SYSTEMD_UNIT_PATH" "$OPENRC_INIT_PATH" "$LAUNCHD_PLIST_PATH"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload 2>/dev/null || true
  fi

  info "正在清理程序文件与配置目录..."
  rm -rf "$INSTALL_DIR" "$CONF_DIR" "$LOG_DIR"
  rm -f \
    "${BIN_DIR}/easytier-core" \
    "${BIN_DIR}/easytier-cli" \
    "${BIN_DIR}/et" \
    "${BIN_DIR}/ET" \
    "$MANAGER_INSTALL_PATH" \
    "${SBIN_DIR}/easytier.sh"

  ok "EasyTier 与 et 管理工具已彻底卸载干净"
}

# ------------------------------------------------------------------------------
# Interactive TUI Menu
# ------------------------------------------------------------------------------

service_submenu() {
  while true; do
    printf '\n%s=== 服务管理子菜单 ===%s\n' "$C_BOLD" "$C_RESET"
    printf '  1) 启动服务 (start)\n'
    printf '  2) 停止服务 (stop)\n'
    printf '  3) 重启服务 (restart)\n'
    printf '  4) 查看详细状态 (status)\n'
    printf '  5) 设置开机自启 (enable)\n'
    printf '  6) 取消开机自启 (disable)\n'
    printf '  0) 返回上级菜单\n'
    local sub_choice
    sub_choice="$(prompt_line "请选择操作" "0")"
    case "$sub_choice" in
      1) service_start ;;
      2) service_stop ;;
      3) service_restart ;;
      4) service_status ;;
      5) service_enable ;;
      6) service_disable ;;
      0) break ;;
      *) warn "无效选项: $sub_choice" ;;
    esac
  done
}

render_dashboard_header() {
  load_state
  local init_sys ver net_name run_badge boot_badge
  init_sys="$(detect_init_system)"
  ver="$(get_installed_version)"
  net_name="$(read_config_field "network_name")"

  if is_service_running; then
    run_badge="${C_GREEN}运行中 (running)${C_RESET}"
  else
    run_badge="${C_YELLOW}未运行 (stopped)${C_RESET}"
  fi

  if is_service_enabled; then
    boot_badge="${C_GREEN}已启用${C_RESET}"
  else
    boot_badge="${C_DIM}未启用${C_RESET}"
  fi

  printf '\n%s============================================================%s\n' "$C_CYAN" "$C_RESET"
  printf '  %sEasyTier 管理控制台 (et v%s)%s\n' "$C_BOLD" "$MANAGER_VERSION" "$C_RESET"
  printf '  仓库: https://github.com/%s/%s\n' "$REPO_OWNER" "$REPO_NAME"
  printf '%s------------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
  printf '  系统平台 : %s / %s (%s)\n' "$OS_TYPE" "$(detect_arch)" "$init_sys"
  printf '  核心版本 : %s\n' "$ver"
  printf '  运行状态 : %s    开机自启: %s\n' "$run_badge" "$boot_badge"
  printf '  当前网络 : %s\n' "${net_name:-未配置}"
  printf '  配置文件 : %s\n' "$CONFIG_FILE"
  printf '%s============================================================%s\n' "$C_CYAN" "$C_RESET"
}

interactive_menu() {
  ensure_root menu
  while true; do
    render_dashboard_header
    cat <<'EOF'
  1) 安装 / 更新 EasyTier 核心
  2) 向导配置组网并自动启动
  3) 服务控制 (启动 / 停止 / 重启 / 自启)
  4) 查看组网状态 (节点 / 对端 / 路由表)
  5) 查看配置文件内容
  6) 手动编辑配置文件 (config.toml)
  7) 查看运行日志
  8) 设置 GitHub 下载加速代理
  9) 更新 et 管理脚本自身
 10) 彻底卸载 EasyTier
  0) 退出
EOF
    printf '%s------------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    local choice
    choice="$(prompt_line "请输入编号 [0-10]" "")"
    case "$choice" in
      1)
        install_easytier_core ""
        pause_enter
        ;;
      2)
        setup_interactive
        pause_enter
        ;;
      3)
        service_submenu
        ;;
      4)
        inspect_network_all || true
        pause_enter
        ;;
      5)
        manage_config show || true
        pause_enter
        ;;
      6)
        manage_config edit || true
        ;;
      7)
        service_logs "" || true
        pause_enter
        ;;
      8)
        configure_proxy ""
        pause_enter
        ;;
      9)
        self_update_manager
        pause_enter
        ;;
      10)
        uninstall_all ""
        exit 0
        ;;
      0|q|exit)
        exit 0
        ;;
      *)
        warn "请输入 0 到 10 之间的有效编号"
        ;;
    esac
  done
}

# ------------------------------------------------------------------------------
# CLI Help & Entrypoint Dispatcher
# ------------------------------------------------------------------------------

print_help() {
  cat <<EOF
EasyTier Manager (et) v${MANAGER_VERSION}
跨平台 EasyTier 安装与服务管理工具 (Linux systemd/OpenRC & macOS launchd)

用法:
  et                              启动交互式管理控制台
  et install [--version vX.Y.Z]   从 EasyTier 官方安装或升级核心组件（含 SHA-256 校验）
  et setup                        启动交互式组网配置向导并自动启动服务
  et setup --name <NET> --secret <SEC> [选项]
                                  非交互式生成 config.toml 配置
      --dhcp                      启用自动 DHCP 分配虚拟 IP（默认）
      --ipv4 <IP/CIDR>            指定静态虚拟 IPv4（如 10.144.144.1/24）
      --no-ipv4 | --relay-only    不分配虚拟 IPv4（纯中继 / SOCKS5 服务端模式）
      --ipv6 | --no-ipv6          开启（默认）或关闭 IPv6 双栈监听与 enable_ipv6
      --protocol <PROTO>          默认传输协议: udp（默认）, tcp, ws, wss, quic
      --socks5 <PORT|URI>         启用内置 SOCKS5 代理（如 7890 或 socks5://0.0.0.0:7890）
      --port <PORT>               主监听起始端口（默认 11010）
      --hostname <NAME>           指定节点主机名
      --peer <URI>                添加对端节点（支持 IPv4/IPv6，如 udp://[2408:xx::1]:11010）
      --subnet <CIDR>             添加子网代理（可多次指定，如 192.168.1.0/24）
      --private-mode              启用私有组网模式
      --latency-first             启用延迟优先路由
      --accept-dns                启用 Magic DNS
      --no-start                  仅生成配置文件，不立即启动服务
  et start | stop | restart       启动 / 停止 / 重启服务
  et enable | disable             开启 / 取消开机自启
  et status                       查看系统服务运行状态
  et peers | routes | node        查看对等节点 / 路由表 / 本机节点信息
  et config [show|edit|path]      查看 / 编辑 / 输出配置文件路径
  et logs [-f]                    查看服务日志（-f 实时追踪）
  et proxy [<URL>|--clear]        设置或清除 GitHub 下载加速代理
  et self-update                  更新 et 管理脚本自身
  et uninstall [--yes]            彻底卸载 EasyTier 服务、配置与快捷方式
  et version                      显示管理器与核心组件版本
  et help                         显示本帮助信息
EOF
}

main() {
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
          --version|-v)
            [ "$#" -ge 2 ] || die "--version 需要版本号参数"
            req_ver="$2"
            shift 2
            ;;
          --proxy)
            [ "$#" -ge 2 ] || die "--proxy 需要 URL 参数"
            GH_PROXY="$2"
            save_state
            shift 2
            ;;
          *)
            die "未知参数: $1"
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
      # Diagnostic/testing helper to inspect generated service definitions
      case "${1:-}" in
        systemd) render_systemd_unit ;;
        openrc)  render_openrc_script ;;
        launchd) render_launchd_plist ;;
        *)       die "用法: et render-service <systemd|openrc|launchd>" ;;
      esac
      ;;
    resolve-asset)
      resolve_asset_name "${1:-v2.7.2}"
      printf '\n'
      ;;
    verify-checksum)
      [ "$#" -eq 3 ] || die "用法: et verify-checksum <archive> <asset_name> <sums_file>"
      verify_asset_checksum "$1" "$2" "$3"
      ;;
    version|-v|--version)
      printf 'easytier-manager: v%s\n' "$MANAGER_VERSION"
      printf 'easytier-core   : %s\n' "$(get_installed_version)"
      ;;
    help|-h|--help)
      print_help
      ;;
    *)
      err "未知子命令: ${cmd}"
      print_help
      exit 1
      ;;
  esac
}

main "$@"
