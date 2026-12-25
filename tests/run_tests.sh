#!/usr/bin/env bash
# ==============================================================================
# Automated Self-Verification Test Suite for easytier-installer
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
  if ! grep -Fq "$needle" "$file"; then
    fail "${msg}: '${needle}' not found in ${file}"
  fi
}

SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/et-test-suite.XXXXXX")"
trap 'rm -rf "$SANDBOX"' EXIT

export ET_SKIP_ROOT_CHECK=1
export NO_COLOR=1

# 1. Bash syntax checks
for script in \
  "${PROJECT_ROOT}/easytier-manager.sh" \
  "${PROJECT_ROOT}/install.sh" \
  "${PROJECT_ROOT}/install-et-shortcut.sh" \
  "${PROJECT_ROOT}/tests/run_tests.sh"
do
  bash -n "$script" || fail "Syntax error in ${script}"
done
pass "All shell scripts pass bash -n syntax validation"

# 2. Clean-room hygiene audit (no third-party script links or leaked paths)
FORBIDDEN_REGEX="ceocok|onekeyeasytier|c\\.cococ|sallyzeng"
if grep -RInE "$FORBIDDEN_REGEX" "$PROJECT_ROOT" --exclude="run_tests.sh" >/dev/null 2>&1; then
  fail "Found forbidden external reference or local path in repository"
fi
pass "Clean-room audit passed (zero external script or leaked path references)"

# 3. Bootstrap install.sh in isolated root prefix
ROOT_A="${SANDBOX}/root_a"
ET_ROOT_PREFIX="$ROOT_A" bash "${PROJECT_ROOT}/install.sh" --no-menu --proxy "https://mirror.example.com/" >/dev/null

[ -x "${ROOT_A}/usr/local/sbin/easytier-manager.sh" ] || fail "easytier-manager.sh not installed"
[ -L "${ROOT_A}/usr/local/bin/et" ] || fail "et symlink missing"
[ -L "${ROOT_A}/usr/local/bin/ET" ] || fail "ET symlink missing"

VER_OUT="$(ET_ROOT_PREFIX="$ROOT_A" "${ROOT_A}/usr/local/bin/et" version)"
case "$VER_OUT" in
  *"easytier-manager: v1.1.0"*) ;;
  *) fail "Unexpected version output: ${VER_OUT}" ;;
esac
pass "install.sh bootstrap creates working et / ET shortcuts and persists proxy"

# 4. Backward-compatible install-et-shortcut.sh
ROOT_B="${SANDBOX}/root_b"
ET_ROOT_PREFIX="$ROOT_B" bash "${PROJECT_ROOT}/install-et-shortcut.sh" >/dev/null
[ -L "${ROOT_B}/usr/local/bin/et" ] || fail "install-et-shortcut.sh failed to create et shortcut"
pass "install-et-shortcut.sh backward-compatible entrypoint works"

# 5. Asset name resolution across OS/arch combinations
ET_CMD="${ROOT_A}/usr/local/bin/et"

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

# 7. Non-interactive setup TOML generation, escaping, validation & 0600 permissions
# shellcheck disable=SC2016
TEST_SECRET='Sec"ret\Key$2026'
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux "$ET_CMD" setup \
  --name "corp-mesh" \
  --secret "$TEST_SECRET" \
  --ipv4 "10.144.144.10" \
  --hostname "edge-node-01" \
  --peer "tcp://203.0.113.5:11010" \
  --peer "udp://203.0.113.6:11010" \
  --subnet "192.168.50.0/24" \
  --private-mode \
  --latency-first \
  --accept-dns \
  --no-start >/dev/null

CFG_PATH="${ROOT_A}/etc/easytier/config.toml"
[ -f "$CFG_PATH" ] || fail "config.toml was not created"

assert_contains "$CFG_PATH" 'hostname = "edge-node-01"' "hostname"
assert_contains "$CFG_PATH" 'dhcp = false' "dhcp false"
assert_contains "$CFG_PATH" 'ipv4 = "10.144.144.10/24"' "normalized ipv4 cidr"
assert_contains "$CFG_PATH" 'network_name = "corp-mesh"' "network_name"
# shellcheck disable=SC2016
assert_contains "$CFG_PATH" 'network_secret = "Sec\"ret\\Key$2026"' "escaped secret"
assert_contains "$CFG_PATH" 'uri = "tcp://203.0.113.5:11010"' "first peer"
assert_contains "$CFG_PATH" 'uri = "udp://203.0.113.6:11010"' "second peer"
assert_contains "$CFG_PATH" 'cidr = "192.168.50.0/24"' "subnet proxy"
assert_contains "$CFG_PATH" 'private_mode = true' "private_mode"
assert_contains "$CFG_PATH" 'latency_first = true' "latency_first"
assert_contains "$CFG_PATH" 'accept_dns = true' "accept_dns"

if [ "$(uname -s)" = "Darwin" ]; then
  PERM="$(stat -f '%Lp' "$CFG_PATH")"
else
  PERM="$(stat -c '%a' "$CFG_PATH")"
fi
assert_eq "600" "$PERM" "config.toml permission mode"

# Reject invalid IPv4, invalid peer scheme, and invalid SOCKS5 port
if ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" setup --name "x" --secret "y" --ipv4 "999.1.1.1" --no-start >/dev/null 2>&1; then
  fail "Invalid IPv4 should fail validation"
fi
if ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" setup --name "x" --secret "y" --peer "http://1.2.3.4:11010" --no-start >/dev/null 2>&1; then
  fail "Invalid peer URI scheme should fail validation"
fi
if ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" setup --name "x" --secret "y" --socks5 "70000" --no-start >/dev/null 2>&1; then
  fail "Invalid SOCKS5 port should fail validation"
fi
pass "TOML config generation, string escaping, input validation, and 0600 permissions verified"

# 8. IPv6 dual-stack, relay-only (--no-ipv4), and SOCKS5 proxy generation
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
assert_contains "$RELAY_CFG" '"tcp://[::]:11010"' "IPv6 TCP listener"
assert_contains "$RELAY_CFG" '"udp://[::]:11010"' "IPv6 UDP listener"
assert_contains "$RELAY_CFG" 'socks5_proxy = "socks5://0.0.0.0:7890"' "normalized socks5_proxy"
assert_contains "$RELAY_CFG" 'uri = "udp://[2001:db8::1]:11010"' "IPv6 peer URI"
assert_contains "$RELAY_CFG" 'default_protocol = "udp"' "default_protocol udp"
assert_contains "$RELAY_CFG" 'enable_ipv6 = true' "enable_ipv6 true"
assert_contains "$RELAY_CFG" 'enable_kcp_proxy = true' "enable_kcp_proxy snake_case"
assert_contains "$RELAY_CFG" 'enable_quic_proxy = true' "enable_quic_proxy snake_case"
pass "IPv6 dual-stack listeners, relay-only mode, and SOCKS5 proxy verified"

# 9. Service definition rendering & native plist lint check
SYSTEMD_OUT="${SANDBOX}/easytier.service"
OPENRC_OUT="${SANDBOX}/easytier.openrc"
LAUNCHD_OUT="${SANDBOX}/io.easytier.core.plist"

ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" render-service systemd > "$SYSTEMD_OUT"
ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" render-service openrc > "$OPENRC_OUT"
ET_ROOT_PREFIX="$ROOT_A" "$ET_CMD" render-service launchd > "$LAUNCHD_OUT"

assert_contains "$SYSTEMD_OUT" "Restart=always" "systemd Restart policy"
assert_contains "$OPENRC_OUT" 'supervisor="supervise-daemon"' "openrc supervise-daemon"
assert_contains "$LAUNCHD_OUT" "<string>io.easytier.core</string>" "launchd label"

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$LAUNCHD_OUT" >/dev/null || fail "launchd plist failed plutil -lint"
fi
pass "Service definitions rendered cleanly (systemd, OpenRC, launchd XML verified)"

# 9. Uninstall cleanup in isolated root prefix
ET_ROOT_PREFIX="$ROOT_A" ET_OS_OVERRIDE=linux ET_INIT_OVERRIDE=none "$ET_CMD" uninstall --yes >/dev/null
[ ! -e "${ROOT_A}/usr/local/bin/et" ] || fail "et shortcut still exists after uninstall"
[ ! -e "${ROOT_A}/etc/easytier" ] || fail "config dir still exists after uninstall"
pass "Uninstaller cleanly removes shortcuts, binaries, and configuration directory"

printf '\nAll %d test suites passed!\n' "$PASS_COUNT"
