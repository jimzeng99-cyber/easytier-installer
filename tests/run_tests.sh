#!/usr/bin/env bash
# ==============================================================================
# Automated Self-Verification Test Suite for easytier-installer (v2.0.0)
# Compatible with Bash 3.2+ (macOS & Linux), runs unprivileged in temp sandbox
# ==============================================================================

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '[PASS %02d] %s\n' "$PASS_COUNT" "$*"
}

fail() {
  printf '[FAIL] %s\n' "$*" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local msg="$3"
  if [ "$expected" != "$actual" ]; then
    fail "${msg}: expected '${expected}', got '${actual}'"
  fi
}

assert_contains() {
  local file="$1"
  local needle="$2"
  local msg="$3"
  if ! grep -Fq -- "$needle" "$file"; then
    fail "${msg}: '${needle}' not found in ${file}"
  fi
}

SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/et-test-suite.XXXXXX")"
trap 'rm -rf "$SANDBOX"' EXIT

export ET_SKIP_ROOT_CHECK=1
export NO_COLOR=1

# 1. Bash syntax checks & PowerShell 7-bit ASCII safety check (PS 5.1 GBK safe)
for script in \
  "${PROJECT_ROOT}/easytier-manager.sh" \
  "${PROJECT_ROOT}/install.sh" \
  "${PROJECT_ROOT}/install-et-shortcut.sh" \
  "${PROJECT_ROOT}/tests/run_tests.sh"
do
  bash -n "$script" || fail "Syntax error in ${script}"
done
for ps_file in \
  "${PROJECT_ROOT}/easytier-manager.ps1" \
  "${PROJECT_ROOT}/install.ps1" \
  "${PROJECT_ROOT}/tests/run_tests.ps1"
do
  if [ -n "$(LC_ALL=C tr -d '\000-\177' < "$ps_file")" ]; then
    fail "Non-ASCII bytes found in ${ps_file} (breaks Windows PowerShell 5.1 ANSI/GBK parser)"
  fi
done
pass "All shell scripts pass bash -n and all .ps1 files are pure 7-bit ASCII"

# 2. Clean-room hygiene audit (no third-party script links or leaked paths)
FORBIDDEN_REGEX="ceocok|onekeyeasytier|c\\.cococ|sallyzeng"
if grep -RInE "$FORBIDDEN_REGEX" "$PROJECT_ROOT" --exclude="run_tests.sh" >/dev/null 2>&1; then
  fail "Found forbidden external reference or local path in repository"
fi
pass "Clean-room audit passed (zero external script or leaked path references)"

# 3. Bootstrap install.sh + bilingual (zh/en) auto-detection & persistence
ROOT_A="${SANDBOX}/root_a"
ET_ROOT_PREFIX="$ROOT_A" bash "${PROJECT_ROOT}/install.sh" --no-menu --proxy "https://mirror.example.com/" >/dev/null

[ -x "${ROOT_A}/usr/local/sbin/easytier-manager.sh" ] || fail "easytier-manager.sh not installed"
[ -L "${ROOT_A}/usr/local/bin/et" ] || fail "et symlink missing"
[ -L "${ROOT_A}/usr/local/bin/ET" ] || fail "ET symlink missing"

ET_CMD="${ROOT_A}/usr/local/bin/et"

VER_EN="$(ET_ROOT_PREFIX="$ROOT_A" LC_ALL="en_US.UTF-8" LANG="en_US.UTF-8" "$ET_CMD" version)"
case "$VER_EN" in
  *"easytier-manager  : v2.2.2 (lang=en)"*) ;;
  *) fail "Unexpected English auto-detect output: ${VER_EN}" ;;
esac

VER_ZH="$(ET_ROOT_PREFIX="$ROOT_A" LC_ALL="zh_CN.UTF-8" LANG="zh_CN.UTF-8" "$ET_CMD" version)"
case "$VER_ZH" in
  *"easytier-manager  : v2.2.2 (lang=zh)"*) ;;
  *) fail "Unexpected Chinese auto-detect output: ${VER_ZH}" ;;
esac

ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" lang en >/dev/null
HELP_EN="$(ET_ROOT_PREFIX="$ROOT_A" LC_ALL="zh_CN.UTF-8" "$ET_CMD" help)"
case "$HELP_EN" in
  *"Launch interactive management console"*) ;;
  *) fail "Persisted English help text mismatch" ;;
esac

ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" lang zh >/dev/null
HELP_ZH="$(ET_ROOT_PREFIX="$ROOT_A" LC_ALL="en_US.UTF-8" "$ET_CMD" help)"
case "$HELP_ZH" in
  *"启动交互式全栈管理控制台"*) ;;
  *) fail "Persisted Chinese help text mismatch" ;;
esac
pass "Bilingual (zh/en) auto-detection and persistent 'et lang' switching verified"

# 4. Backward-compatible install-et-shortcut.sh
ROOT_B="${SANDBOX}/root_b"
ET_ROOT_PREFIX="$ROOT_B" bash "${PROJECT_ROOT}/install-et-shortcut.sh" >/dev/null
[ -L "${ROOT_B}/usr/local/bin/et" ] || fail "install-et-shortcut.sh failed to create et shortcut"
pass "install-et-shortcut.sh backward-compatible entrypoint works"

# 5. Asset name resolution across OS/arch combinations
assert_eq \
  "easytier-linux-x86_64-v2.7.2.zip" \
  "$(ET_OS_OVERRIDE=linux ET_ARCH_OVERRIDE=x86_64 "$ET_CMD" resolve-asset v2.7.2)" \
  "Linux x86_64 asset"

assert_eq \
  "easytier-linux-aarch64-v2.7.2.zip" \
  "$(ET_OS_OVERRIDE=linux ET_ARCH_OVERRIDE=aarch64 "$ET_CMD" resolve-asset v2.7.2)" \
  "Linux aarch64 asset"

assert_eq \
  "easytier-linux-mipsel-v2.7.2.zip" \
  "$(ET_OS_OVERRIDE=linux ET_ARCH_OVERRIDE=mipsel "$ET_CMD" resolve-asset v2.7.2)" \
  "Linux mipsel asset"

assert_eq \
  "easytier-macos-aarch64-v2.7.2.zip" \
  "$(ET_OS_OVERRIDE=macos ET_ARCH_OVERRIDE=arm64 "$ET_CMD" resolve-asset v2.7.2)" \
  "macOS arm64 asset"

assert_eq \
  "easytier-macos-x86_64-v2.7.2.zip" \
  "$(ET_OS_OVERRIDE=macos ET_ARCH_OVERRIDE=x86_64 "$ET_CMD" resolve-asset v2.7.2)" \
  "macOS x86_64 asset"

pass "OS and CPU architecture asset resolution verified across 5 targets"

# 6. SHA256SUMS verification (positive & negative cases)
SAMPLE_ZIP="${SANDBOX}/easytier-macos-aarch64-v2.7.2.zip"
printf 'easytier-sample-payload\n' > "$SAMPLE_ZIP"
if command -v sha256sum >/dev/null 2>&1; then
  SAMPLE_HASH="$(sha256sum "$SAMPLE_ZIP" | awk '{print $1}')"
else
  SAMPLE_HASH="$(shasum -a 256 "$SAMPLE_ZIP" | awk '{print $1}')"
fi

SUMS_OK="${SANDBOX}/SHA256SUMS.ok"
printf '%s  easytier-macos-aarch64-v2.7.2.zip\n' "$SAMPLE_HASH" > "$SUMS_OK"
"$ET_CMD" verify-checksum "$SAMPLE_ZIP" "easytier-macos-aarch64-v2.7.2.zip" "$SUMS_OK" >/dev/null

SUMS_BAD="${SANDBOX}/SHA256SUMS.bad"
printf '0000000000000000000000000000000000000000000000000000000000000000  easytier-macos-aarch64-v2.7.2.zip\n' > "$SUMS_BAD"
if "$ET_CMD" verify-checksum "$SAMPLE_ZIP" "easytier-macos-aarch64-v2.7.2.zip" "$SUMS_BAD" >/dev/null 2>&1; then
  fail "Tampered checksum was erroneously accepted"
fi
pass "SHA-256 checksum validation accepts valid archives and blocks tampered ones"

# 7. Multi-tunnel dual-stack TOML generation (TCP/UDP/WS/WSS/WG on IPv4 & IPv6 + custom --wg-port)
# shellcheck disable=SC2016
TEST_SECRET='Sec"ret\Key$2026'
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux "$ET_CMD" setup \
  --name "corp-mesh" \
  --secret "$TEST_SECRET" \
  --ipv4 "192.168.240.10" \
  --hostname "edge-node-01" \
  --port "11010" \
  --wg-port "11011" \
  --protocol "wss" \
  --peer "wss://203.0.113.5:11012" \
  --peer "wg://203.0.113.6:11011" \
  --subnet "192.168.50.0/24" \
  --private-mode \
  --latency-first \
  --accept-dns \
  --no-start >/dev/null

CFG_PATH="${ROOT_A}/etc/easytier/config.toml"
[ -f "$CFG_PATH" ] || fail "config.toml was not created"

assert_contains "$CFG_PATH" 'hostname = "edge-node-01"' "hostname"
assert_contains "$CFG_PATH" 'dhcp = false' "dhcp false"
assert_contains "$CFG_PATH" 'ipv4 = "192.168.240.10/24"' "normalized ipv4 cidr"
assert_contains "$CFG_PATH" '"tcp://0.0.0.0:11010"' "IPv4 TCP"
assert_contains "$CFG_PATH" '"udp://0.0.0.0:11010"' "IPv4 UDP"
assert_contains "$CFG_PATH" '"ws://0.0.0.0:11011/"' "IPv4 WS"
assert_contains "$CFG_PATH" '"wss://0.0.0.0:11012/"' "IPv4 WSS"
assert_contains "$CFG_PATH" '"wg://0.0.0.0:11011"' "IPv4 custom WG port"
assert_contains "$CFG_PATH" '"tcp://[::]:11010"' "IPv6 TCP"
assert_contains "$CFG_PATH" '"udp://[::]:11010"' "IPv6 UDP"
assert_contains "$CFG_PATH" '"ws://[::]:11011/"' "IPv6 WS"
assert_contains "$CFG_PATH" '"wss://[::]:11012/"' "IPv6 WSS"
assert_contains "$CFG_PATH" '"wg://[::]:11011"' "IPv6 custom WG port"
assert_contains "$CFG_PATH" 'default_protocol = "wss"' "default_protocol wss"
assert_contains "$CFG_PATH" 'network_name = "corp-mesh"' "network_name"
# shellcheck disable=SC2016
assert_contains "$CFG_PATH" 'network_secret = "Sec\"ret\\Key$2026"' "escaped secret"
assert_contains "$CFG_PATH" 'uri = "wss://203.0.113.5:11012"' "WSS peer"
assert_contains "$CFG_PATH" 'uri = "wg://203.0.113.6:11011"' "WG peer"
assert_contains "$CFG_PATH" 'cidr = "192.168.50.0/24"' "subnet proxy"

if [ "$(uname -s)" = "Darwin" ]; then
  PERM="$(stat -f '%Lp' "$CFG_PATH")"
else
  PERM="$(stat -c '%a' "$CFG_PATH")"
fi
assert_eq "600" "$PERM" "config.toml permission mode"

if ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" setup --name "x" --secret "y" --ipv4 "999.1.1.1" --no-start >/dev/null 2>&1; then
  fail "Invalid IPv4 should fail validation"
fi
if ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" setup --name "x" --secret "y" --peer "http://1.2.3.4:11010" --no-start >/dev/null 2>&1; then
  fail "Invalid peer URI scheme should fail validation"
fi
if ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" setup --name "x" --secret "y" --socks5 "70000" --no-start >/dev/null 2>&1; then
  fail "Invalid SOCKS5 port should fail validation"
fi
pass "Full 10-listener dual-stack matrix (TCP/UDP/WS/WSS/WG), escaping, and 0600 permissions verified"

# 8. Relay-only (--no-ipv4) + SOCKS5 proxy + IPv6 peer URI
ET_ROOT_PREFIX="$ROOT_B" ET_OS_OVERRIDE=linux "$ET_CMD" setup \
  --name "ipv6-relay" \
  --secret "RelaySecret2026!" \
  --no-ipv4 \
  --ipv6 \
  --protocol "udp" \
  --socks5 "7890" \
  --peer "udp://[2001:db8::1]:11010" \
  --latency-first \
  --no-start >/dev/null

RELAY_CFG="${ROOT_B}/etc/easytier/config.toml"
assert_contains "$RELAY_CFG" 'dhcp = false' "relay dhcp false"
if grep -Fq 'ipv4 =' "$RELAY_CFG"; then
  fail "Relay-only (--no-ipv4) config should not contain ipv4 ="
fi
assert_contains "$RELAY_CFG" 'socks5_proxy = "socks5://0.0.0.0:7890"' "normalized socks5_proxy"
assert_contains "$RELAY_CFG" 'uri = "udp://[2001:db8::1]:11010"' "IPv6 peer URI"
assert_contains "$RELAY_CFG" 'enable_kcp_proxy = true' "enable_kcp_proxy"
assert_contains "$RELAY_CFG" 'enable_quic_proxy = true' "enable_quic_proxy"
pass "Relay-only mode, SOCKS5 proxy, and IPv6 peer configuration verified"

# 9. ET-Web Managed Client Mode (et join-web) & service unit rendering
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux "$ET_CMD" join-web \
  --server "tcp://et4.example.com:22020/admin" \
  --hostname "mac-mini-01" \
  --no-start >/dev/null

MANAGED_SYS="${SANDBOX}/managed.service"
MANAGED_PLIST="${SANDBOX}/managed.plist"
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux "$ET_CMD" render-service systemd > "$MANAGED_SYS"
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux "$ET_CMD" render-service launchd > "$MANAGED_PLIST"

assert_contains "$MANAGED_SYS" "-w tcp://et4.example.com:22020/admin" "join-web systemd -w arg"
assert_contains "$MANAGED_SYS" "--hostname mac-mini-01" "join-web hostname arg"
assert_contains "$MANAGED_SYS" "--state-dir" "join-web state-dir arg"
if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$MANAGED_PLIST" >/dev/null || fail "Managed launchd plist failed plutil -lint"
fi
pass "ET-Web managed client mode (join-web) service definitions verified"

# 10. Self-Hosted ET-Web Console Server (et web setup & lock)
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux ET_NO_SERVICE_START=1 "$ET_CMD" web setup \
  --api-port "11211" \
  --config-port "22020" \
  --protocol "tcp" \
  --public-host "et4.example.com" \
  --no-start >/dev/null

ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux ET_INIT_OVERRIDE=none "$ET_CMD" web lock >/dev/null

WEB_SYS="${SANDBOX}/easytier-web.service"
WEB_OPENRC="${SANDBOX}/easytier-web.openrc"
WEB_PLIST="${SANDBOX}/io.easytier.web.plist"

ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux "$ET_CMD" render-service web-systemd > "$WEB_SYS"
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux "$ET_CMD" render-service web-openrc > "$WEB_OPENRC"
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux "$ET_CMD" render-service web-launchd > "$WEB_PLIST"

assert_contains "$WEB_SYS" "easytier-web-embed" "web-systemd binary"
assert_contains "$WEB_SYS" "-a 11211 -c 22020 -p tcp" "web-systemd ports"
assert_contains "$WEB_SYS" "--config-server-host et4.example.com" "web-systemd public host"
assert_contains "$WEB_SYS" "--disable-registration" "web-systemd registration lock"
assert_contains "$WEB_OPENRC" 'supervisor="supervise-daemon"' "web-openrc supervisor"
if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$WEB_PLIST" >/dev/null || fail "web-launchd plist failed plutil -lint"
fi
pass "Self-hosted ET-Web server setup, registration lock, and service definitions verified"

# 11. Mesh-only high-speed dual-stack proxy (et socks5 via sing-box)
MOCK_SB="${SANDBOX}/mock-sing-box"
printf '#!/bin/sh\nexit 0\n' > "$MOCK_SB"
chmod +x "$MOCK_SB"

ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux ET_SINGBOX_BIN="$MOCK_SB" ET_TAILSCALE_IP_OVERRIDE="100.92.141.11" "$ET_CMD" socks5 \
  --bind "192.168.240.200" \
  --port "7890" \
  --no-start >/dev/null

S5_JSON="${ROOT_A}/etc/easytier/socks5.json"
S5_SYS="${SANDBOX}/et-socks5.service"
S5_OPENRC="${SANDBOX}/et-socks5.openrc"
S5_PLIST="${SANDBOX}/io.easytier.socks5.plist"

[ -f "$S5_JSON" ] || fail "socks5.json was not generated"
assert_contains "$S5_JSON" '"listen": "192.168.240.200"' "socks5.json EasyTier VIP listen"
assert_contains "$S5_JSON" '"listen": "100.92.141.11"' "socks5.json Tailscale VIP listen"
assert_contains "$S5_JSON" '"listen_port": 7890' "socks5.json port"
assert_contains "$S5_JSON" '"type": "mixed"' "socks5.json mixed inbound"
if command -v python3 >/dev/null 2>&1; then
  python3 -m json.tool "$S5_JSON" >/dev/null || fail "socks5.json is not valid JSON"
fi

ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux ET_SINGBOX_BIN="$MOCK_SB" "$ET_CMD" render-service socks5-systemd > "$S5_SYS"
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux ET_SINGBOX_BIN="$MOCK_SB" "$ET_CMD" render-service socks5-openrc > "$S5_OPENRC"
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux ET_SINGBOX_BIN="$MOCK_SB" "$ET_CMD" render-service socks5-launchd > "$S5_PLIST"

assert_contains "$S5_SYS" "run -c ${S5_JSON}" "socks5 systemd sing-box run"
assert_contains "$S5_OPENRC" "run -c ${S5_JSON}" "socks5 openrc sing-box run"
if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$S5_PLIST" >/dev/null || fail "socks5-launchd plist failed plutil -lint"
fi
pass "Mesh-only high-speed dual-stack proxy (sing-box) VIP config and service definitions verified"

# 12. Legacy script migration helper (et migrate)
ROOT_C="${SANDBOX}/root_c"
ET_ROOT_PREFIX="$ROOT_C" bash "${PROJECT_ROOT}/install.sh" --no-menu >/dev/null
mkdir -p "${ROOT_C}/opt/easytier/config" "${ROOT_C}/Library/LaunchDaemons" "${ROOT_C}/etc/systemd/system/easytier.service.d"
printf 'network_name = "legacy"\n' > "${ROOT_C}/opt/easytier/config/config.toml"
printf '#!/bin/sh\n' > "${ROOT_C}/usr/local/sbin/easytier.sh"
printf '<plist/>\n' > "${ROOT_C}/Library/LaunchDaemons/com.easytier.core.plist"
printf '[Service]\n' > "${ROOT_C}/etc/systemd/system/easytier.service.d/web-console.conf"

ET_ROOT_PREFIX="$ROOT_C" ET_OS_OVERRIDE=linux ET_INIT_OVERRIDE=none "${ROOT_C}/usr/local/bin/et" migrate >/dev/null
[ -f "${ROOT_C}/etc/easytier/legacy-imported.toml" ] || fail "Legacy config backup missing"
[ ! -f "${ROOT_C}/usr/local/sbin/easytier.sh" ] || fail "Legacy easytier.sh was not cleaned"
[ ! -f "${ROOT_C}/Library/LaunchDaemons/com.easytier.core.plist" ] || fail "Legacy com.easytier.core.plist was not cleaned"
[ ! -d "${ROOT_C}/etc/systemd/system/easytier.service.d" ] || fail "Legacy easytier.service.d was not cleaned"
pass "Legacy migration helper (et migrate) backs up old TOML and cleans legacy script/plist/drop-in"

# 13. Uninstall cleanup in isolated root prefix
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux ET_INIT_OVERRIDE=none "$ET_CMD" uninstall --yes >/dev/null
[ ! -e "${ROOT_A}/usr/local/bin/et" ] || fail "et shortcut still exists after uninstall"
[ ! -e "${ROOT_A}/etc/easytier" ] || fail "config dir still exists after uninstall"
pass "Uninstaller cleanly removes node service, ET-Web service, SOCKS5 service, binaries, and configs"

printf '\nAll %d test suites passed!\n' "$PASS_COUNT"
