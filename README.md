# EasyTier Installer & Fleet Manager (`et`)

[![CI](https://github.com/jimzeng99-cyber/easytier-installer/actions/workflows/ci.yml/badge.svg)](https://github.com/jimzeng99-cyber/easytier-installer/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)

面向 **Linux** 与 **macOS** 的全栈 [EasyTier](https://github.com/EasyTier/EasyTier) 一键安装、全协议双栈组网（`TCP` / `UDP` / `WS` / `WSS` / `WG`）与私有 **ET-Web 集群管理**工具。直接对接官方 GitHub Releases 并执行 `SHA256SUMS` 完整性校验，兼顾单机独立运行与多节点集群集中管控。

A clean-room, self-contained installer, multi-tunnel configurator, and self-hosted **ET-Web** fleet manager for [EasyTier](https://github.com/EasyTier/EasyTier) on **Linux** (`systemd`, Alpine `OpenRC`) and **macOS** (`launchd`).

---

## 核心亮点 / Highlights

- **全协议 IPv4 + IPv6 双栈隧道矩阵**：
  - 默认同时开启 `tcp`、`udp`、`ws`、`wss`（TLS 抗 QoS 干扰）、`wg`（WireGuard 高稳定隧道）共 **10 组 IPv4/IPv6 双栈监听器**，并启用 `KCP` / `QUIC` 抗丢包代理。
  - 当运营商对普通 UDP 限速或阻断时，客户端可随时切换 `wss://` 或 `wg://`（支持自定义 `--wg-port` 兼容存量网络）稳定直连。
- **内置私有 ET-Web 总控台与受管接入**：
  - **服务端（`et web`）**：一键将官方 `easytier-web-embed`（内嵌前端 + REST API + SQLite）部署为系统守护进程，支持一键锁定新用户注册（`et web lock`）。
  - **客户端（`et join-web`）**：一行命令将 Linux VPS / Mac mini 注册到自建面板，持久化 `--state-dir` 设备标识，后续在浏览器内集中修改虚拟 IP、对端协议、子网路由与 SOCKS5。
- **跨平台原生进程守护**：
  - **Linux (Debian / Ubuntu / RHEL / Arch 等)**：`systemd`（`Restart=always`）
  - **Alpine Linux**：`OpenRC` + `supervise-daemon`
  - **macOS (Apple Silicon & Intel)**：`launchd` `LaunchDaemons`（`KeepAlive` + 自动移除 Gatekeeper Quarantine 属性）
- **存量节点平滑迁移（`et migrate`）**：自动备份导入旧配置并清理旧版第三方脚本残留，实现多节点滚动升级零断网。
- **最小权限安全设计**：自动生成的配置文件与状态文件均强制设为 `0600` 权限，严防组网密钥泄露。

---

## 快速安装 / Quick Install

### 1. 一键安装并进入交互式全栈控制台

```bash
curl -fsSL https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.sh | sudo bash
```

### 2. 静默安装管理命令与最新核心组件（适合批量脚本部署）

```bash
curl -fsSL https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.sh \
  | sudo bash -s -- --with-core --no-menu
```

### 3. 通过自定义 GitHub 镜像加速安装（可选）

```bash
curl -fsSL https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.sh \
  | sudo bash -s -- --proxy https://ghfast.top --with-core
```

安装完成后，在任意位置运行 `et`（或 `ET`）即可唤出管理控制台；非 root 用户运行时会自动通过 `sudo` 提权。

---

## 集群集中管理实战（10+ 节点推荐架构）

当拥有多台 Linux VPS、macOS 主机、Windows 电脑与软路由时，推荐使用 **1 台主力公网 VPS 部署私有 ET-Web + 其余设备受管接入**：

### 第一步：在主力公网 VPS 部署私有 ET-Web 面板

```bash
sudo et install
sudo et web setup \
  --api-port 11211 \
  --config-port 22020 \
  --protocol udp \
  --public-host "203.0.113.10"
```

1. 放行防火墙 **TCP `11211`**（网页与 API）与 **UDP `22020`**（配置同步，默认双栈监听 IPv4/IPv6）。
2. 浏览器访问 `http://203.0.113.10:11211` 注册管理员账号并创建虚拟网络。
3. 注册完成后，立即锁定注册防止陌生人接入：
   ```bash
   sudo et web lock
   ```

### 第二步：其余节点一键接入面板

- **Linux VPS / Mac mini**：
  ```bash
  sudo et install
  sudo et join-web --server "udp://203.0.113.10:22020/你的账号名" --hostname "hk-vps-01"
  ```
- **Windows 电脑**：打开官方 `EasyTier GUI` 客户端，选择 **Web 配置** 模式，填入 `udp://203.0.113.10:22020/你的账号名` 即可上线。
- **OpenWrt 软路由**：在 `luci-app-easytier` 插件中切换为 Web 配置并填入同一地址。

---

## 本地多隧道独立组网示例（免面板 TOML 模式）

如果不使用 Web 面板，也可直接用 `et setup` 生成全协议双栈 `config.toml`：

### 场景 A：公网入口 / 中继 / SOCKS5 节点（开启全协议 IPv4+IPv6 监听与兼容 WG 端口）

```bash
sudo et setup \
  --name "prod-mesh" \
  --secret "YourStrongSecret2026!" \
  --ipv4 "192.168.240.1/24" \
  --hostname "gateway-vps" \
  --port 11010 \
  --wg-port 11011 \
  --ipv6 \
  --protocol udp \
  --socks5 7890 \
  --private-mode \
  --latency-first
```

默认生成的双栈监听矩阵如下（对端可任选最稳的协议连入）：

| 隧道协议 | IPv4 监听地址 | IPv6 监听地址 | 适用场景 |
| --- | --- | --- | --- |
| **TCP / UDP** | `0.0.0.0:11010` | `[::]:11010` | 常规低延迟 P2P 直连与 IPv6 直连 (`udp6`) |
| **WS** | `0.0.0.0:11011/` | `[::]:11011/` | WebSocket 兼容传输 |
| **WSS (TLS)** | `0.0.0.0:11012/` | `[::]:11012/` | 突破严格防火墙或运营商 UDP QoS 限速 |
| **WireGuard** | `0.0.0.0:11013` (或自定义) | `[::]:11013` | 长连接高稳定加密隧道 (`wg://`) |

### 场景 B：内网 Mac / NAS 优先使用 WSS 与 WG 多路冗余接入并共享子网

```bash
sudo et setup \
  --name "prod-mesh" \
  --secret "YourStrongSecret2026!" \
  --ipv4 "192.168.240.2/24" \
  --hostname "office-mac-mini" \
  --protocol wss \
  --peer "wss://203.0.113.10:11012" \
  --peer "wg://203.0.113.10:11011" \
  --subnet "192.168.10.0/24" \
  --private-mode \
  --latency-first
```

---

## 存量服务器平滑迁移步骤 / Rolling Migration

针对已运行旧版脚本的多节点网络，按以下顺序逐台操作可实现**全程零断网迁移**：

1. **务必通过公网 IP SSH 登录目标 VPS**（避免通过虚拟内网 IP 修改自身导致瞬断）。
2. 安装本工具并执行迁移清理：
   ```bash
   curl -fsSL https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.sh \
     | sudo bash -s -- --with-core --no-menu
   sudo et migrate
   ```
3. 选择接入 `sudo et join-web --server ...`（在网页面板分配原固定虚拟 IP）或使用 `sudo et setup ...` 重新生成标准配置。
4. 运行 `sudo et peers` 确认与其他存量节点握手正常（`p2p`）后，再迁移下一台机器；最后迁移内网终端设备。

---

## CLI 命令全集 / Command Reference

| 命令 | 功能说明 |
| --- | --- |
| `et` | 启动交互式全栈管理控制台 |
| `et install [--version v2.7.2]` | 安装或升级官方 `core` / `cli` / `web-embed`（含 SHA-256 校验） |
| `et setup [options]` | 交互式或非交互式生成本地多隧道 `config.toml` 并启动服务 |
| `et join-web [--server <URI>]` | 将当前节点切换为 ET-Web 远程受管模式并启动服务 |
| `et web setup [options]` | 部署并启动自建私有 `easytier-web-embed` 总控面板服务 |
| `et web lock` / `et web unlock` | 锁定 / 开放私有 ET-Web 面板的新用户注册 |
| `et web status` / `et web logs` | 查看私有 ET-Web 面板运行状态与日志 |
| `et start` / `stop` / `restart` | 启动 / 停止 / 重启本机 EasyTier 节点服务 |
| `et enable` / `disable` | 开启 / 取消本机节点服务开机自启 |
| `et status` / `logs [-f]` | 查看节点服务状态与实时日志 |
| `et peers` / `routes` / `node` | 查询对等节点活跃隧道类型（`wss`/`wg`/`udp6`）、路由表与本机状态 |
| `et config [show\|edit\|path]` | 预览、编辑或输出本地 `config.toml` 路径 |
| `et migrate` | 检测备份旧配置并清理第三方旧版脚本残留 |
| `et proxy [<URL>\|--clear]` | 设置或清除 GitHub 下载加速镜像前缀 |
| `et self-update` | 在线更新 `et` 管理脚本自身 |
| `et uninstall [--yes]` | 停止所有服务并彻底卸载二进制、配置及快捷命令 |

---

## 本地自动化测试 / Automated Tests

```bash
bash tests/run_tests.sh
```

---

## 开源许可 / License

本项目基于 [MIT License](./LICENSE) 开源。上游组件 [EasyTier](https://github.com/EasyTier/EasyTier) 遵循其官方许可证（LGPL-3.0）。
