# EasyTier Cross-Platform Installer & Fleet Manager (`et` v2.0)

[![CI](https://github.com/jimzeng99-cyber/easytier-installer/actions/workflows/ci.yml/badge.svg)](https://github.com/jimzeng99-cyber/easytier-installer/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)

A clean-room, cross-platform one-click installer, full dual-stack multi-tunnel configurator (`TCP` / `UDP` / `WS` / `WSS` / `WG`), and self-hosted **ET-Web** fleet manager for [EasyTier](https://github.com/EasyTier/EasyTier) across **Linux**, **macOS**, and **Windows** — featuring **automatic Chinese / English (`zh` / `en`) language detection** and official `SHA256SUMS` verification.

面向 **Linux**、**macOS** 与 **Windows** 全平台的 [EasyTier](https://github.com/EasyTier/EasyTier) 一键安装、全协议双栈组网（`TCP` / `UDP` / `WS` / `WSS` / `WG`）与私有 **ET-Web 集群管理**工具。原生支持**中/英双语自动识别与实时切换**，直接对接官方 Releases 并执行 `SHA256SUMS` 完整性校验。

---

## Quick Install / 一键安装

### Linux & macOS

**Interactive Console (Auto-detects English / 中文):**
```bash
curl -fsSL https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.sh | sudo bash
```

**Silent Headless Install (Ideal for Servers & Automation):**
```bash
curl -fsSL https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.sh \
  | sudo bash -s -- --with-core --no-menu
```

### Windows (PowerShell as Administrator / 管理员运行 PowerShell)

**Interactive Console:**
```powershell
irm https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.ps1 | iex
```

**One-Line Unattended ET-Web Enrollment (一键静默安装并接入 ET-Web 面板):**
```powershell
$env:ET_SERVER="tcp://your-et-web.example.com:22020/your_username"; irm https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.ps1 | iex
```

After installation on **any** platform (Linux, macOS, or Windows), simply run `et` in your terminal to open the management console, or use CLI subcommands directly!

---

## Key Features / 核心特性

- **All-Platform Native Daemons / 全平台原生后台守护**:
  - **Linux**: `systemd` (`Restart=always`) & Alpine `OpenRC` (`supervise-daemon`)
  - **macOS**: `launchd` `LaunchDaemons` (`KeepAlive` + Gatekeeper quarantine auto-removal)
  - **Windows**: Official `easytier-cli.exe service` Windows SCM service (runs at boot before login, auto-restarts on failure, auto-extracts `wintun.dll` / `Packet.dll`, and configures Windows Firewall inbound rules)
- **Auto-Detected Bilingual UI (`zh` / `en`) / 中英双语自适应**:
  - Automatically detects OS/terminal locale (`LANG` / `CurrentUICulture`); switch anytime via menu or `et lang en` / `et lang zh` / `et lang auto`.
- **10-Listener Dual-Stack Multi-Tunnel Matrix / 10 路全协议双栈监听**:
  - Simultaneously binds `tcp`, `udp`, `ws`, `wss` (TLS anti-throttling), and `wg` (WireGuard) across both IPv4 (`0.0.0.0`) and IPv6 (`[::]`), with `KCP` & `QUIC` loss-resistant proxies enabled.
- **Self-Hosted ET-Web Fleet Control / 内置私有 ET-Web 集群管理**:
  - Deploy `easytier-web-embed` on a hub VPS (`et web setup`), lock public sign-ups (`et web lock`), and enroll Linux, macOS, and Windows nodes with a single `et join-web` command.
- **Official Upstream & SHA-256 Verification / 官方直连与安全校验**:
  - Fetches releases directly from `EasyTier/EasyTier` and validates `SHA256SUMS`; protects local configs with `0600` permissions (BOM-free UTF-8 on Windows).

---

## Fleet Management Workflow / 多设备集群管控实战

### 1. Deploy Private ET-Web Console on Main Hub VPS (主力公网 VPS 部署面板)

```bash
sudo et install
sudo et web setup \
  --api-port 11211 \
  --config-port 22020 \
  --protocol tcp \
  --public-host "et4.example.com"
```

1. Open `http://et4.example.com:11211` (or reverse-proxy via Nginx HTTPS `443`) and register your admin account.
2. Immediately lock new user registrations:
   ```bash
   sudo et web lock
   ```

### 2. Enroll Member Machines Across All OSes (全平台节点一键受管接入)

- **Linux / macOS**:
  ```bash
  sudo et join-web --server "tcp://et4.example.com:22020/your_username"
  ```
- **Windows (Administrator PowerShell or CMD)**:
  ```powershell
  et join-web --server "tcp://et4.example.com:22020/your_username"
  ```

### 3. Enable Safe Mesh-Only High-Speed Dual-Stack Proxy (一键开启内网高速双栈代理)

EasyTier's built-in `--socks5` binds to `0.0.0.0` (exposing an unauthenticated port on public VPSes) and only forwards IPv4 targets. Use `et socks5` on any Linux exit VPS to automatically reuse local `sing-box` / `xray` (or auto-download official `sing-box`) bound **strictly to your private EasyTier virtual IPv4** (`192.168.x.x:7890`) — and if **Tailscale** (`tailscale0` `100.x.x.x`) is present on the host, it automatically dual-binds both private mesh IPs while staying completely invisible to public scanners, featuring **automatic Happy Eyeballs IPv4/IPv6 selection** and Linux kernel zero-copy throughput:

```bash
# Auto-detects this node's EasyTier virtual IPv4 & starts high-speed mixed (SOCKS5 + HTTP) proxy
sudo et socks5

# Customize port or turn off:
sudo et socks5 --port 7890
sudo et socks5 off
```

---

## Standalone Multi-Tunnel Setup / 免面板本地多隧道示例

```bash
sudo et setup \
  --name "prod-mesh" \
  --secret "YourStrongSecret2026!" \
  --ipv4 "192.168.240.10/24" \
  --hostname "edge-gateway" \
  --protocol wss \
  --wg-port 11013 \
  --socks5 7890 \
  --peer "wss://hub.example.com:11012" \
  --subnet "192.168.1.0/24" \
  --private-mode \
  --latency-first
```

---

## Unified CLI Reference / 跨平台统一命令速查

| Command | Description / 功能说明 |
| --- | --- |
| `et` | Launch interactive console / 启动交互式控制台 |
| `et install [--version v2.7.2 \| --nightly]` | Install Stable or Nightly binaries / 安装最新正式版或 Nightly 开发版 |
| `et join-web --server <URI>` | Enroll node into ET-Web console / 一键接入 ET-Web 面板 |
| `et setup [options]` | Generate multi-tunnel `config.toml` & start / 生成多隧道配置并启动 |
| `et web [setup\|lock\|unlock\|status]` | Manage self-hosted ET-Web server (Linux/macOS) / 管理私有 ET-Web 面板 |
| `et socks5 [on\|off\|status\|--port N]` | Mesh-only dual-stack (IPv4+IPv6) SOCKS5 exit / 仅限虚拟内网的安全双栈 SOCKS5 |
| `et start` / `stop` / `restart` | Control background system service / 启停后台系统服务 |
| `et status` | Show system service status / 查看服务状态 |
| `et peers` / `routes` / `node` | Inspect peers, active tunnels & routes / 查看对端隧道与路由表 |
| `et lang [zh\|en\|auto]` | Switch UI language (`中文` / `English`) / 切换界面语言 |
| `et migrate` | Clean up legacy scripts & import old config (Unix) / 迁移清理旧脚本 |
| `et proxy [<URL>\|--clear]` | Configure GitHub download mirror / 配置 GitHub 下载加速镜像 |
| `et uninstall [--yes]` | Completely remove service, binaries & configs / 彻底卸载 |

---

## File Locations / 各平台安装路径

| Component | Linux | macOS | Windows |
| --- | --- | --- | --- |
| Binaries | `/opt/easytier/bin/` | `/opt/easytier/bin/` | `C:\Program Files\EasyTier\bin\` |
| Global CLI | `/usr/local/bin/et` | `/usr/local/bin/et` | `C:\Program Files\EasyTier\bin\et.cmd` |
| Config Dir | `/etc/easytier/` | `/usr/local/etc/easytier/` | `C:\ProgramData\EasyTier\` |
| Service | `systemd` / `OpenRC` | `launchd` (`io.easytier.core`) | Windows Service (`easytier`) |

---

## Running Automated Tests / 运行自动化测试

```bash
# Linux & macOS
bash tests/run_tests.sh
```

```powershell
# Windows (PowerShell 5.1 or PowerShell 7)
.\tests\run_tests.ps1
```

---

## License / 开源协议

Released under the [MIT License](./LICENSE). Upstream [EasyTier](https://github.com/EasyTier/EasyTier) binaries are distributed under their official license (LGPL-3.0).
