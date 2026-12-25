# EasyTier Installer & Service Manager (`et`)

[![CI](https://github.com/jimzeng99-cyber/easytier-installer/actions/workflows/ci.yml/badge.svg)](https://github.com/jimzeng99-cyber/easytier-installer/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)

一套面向 **Linux** 与 **macOS** 的独立、轻量级 [EasyTier](https://github.com/EasyTier/EasyTier) 一键安装与原生服务管理工具。直接拉取官方 GitHub Release 预编译二进制并执行 `SHA256SUMS` 完整性校验，同时支持**交互式终端面板**与**非交互式 CLI 自动化命令**。

A clean, self-contained installer and native daemon manager for [EasyTier](https://github.com/EasyTier/EasyTier) on **Linux** (`systemd`, Alpine `OpenRC`) and **macOS** (`launchd`), featuring official `SHA256SUMS` verification, guided `config.toml` generation, and both an interactive TUI menu and non-interactive CLI subcommands.

---

## 核心特性 / Features

- **官方直连与安全校验**：自动识别系统与 CPU 架构（`x86_64`、`aarch64`、`armv7`、`armv7hf`、`mips`、`mipsel`、`riscv64`、`loongarch64`、`ppc64le`），直接从 `EasyTier/EasyTier` 官方 Releases 下载并校验 `SHA256SUMS`。
- **原生 IPv6 双栈与内置 SOCKS5 支持**：默认同时监听 IPv4（`0.0.0.0`）与 IPv6（`[::]`）端口并开启 `enable_ipv6 = true`，支持公网 IPv6 点对点直连、纯中继无虚拟 IP 服务端模式（`--no-ipv4`）以及一键开启 `socks5_proxy`。
- **多平台原生进程守护**：
  - **Linux (Debian / Ubuntu / RHEL / Arch 等)**：`systemd` 服务守护（`Restart=always`）。
  - **Alpine Linux**：`OpenRC` + `supervise-daemon` 守护。
  - **macOS (Apple Silicon & Intel)**：`launchd` 系统级 `LaunchDaemons` 守护（`KeepAlive` + 自动清理 Quarantine 属性）。
- **双模式操作体验**：
  - 终端直接输入 `et` 打开交互式管理面板。
  - 支持完整 CLI 子命令（`et setup`、`et status`、`et peers`、`et routes`、`et logs` 等），便于批量脚本与自动化运维。
- **最小权限安全配置**：自动生成标准 TOML 配置文件，默认强制 `0600` 权限保护 `network_secret` 组网密钥。
- **可选加速代理**：支持自定义 GitHub 下载镜像前缀（`--proxy` 或 `et proxy`），适配受限网络环境。

---

## 快速安装 / Quick Install

### 1. 一键安装并打开交互式面板

```bash
curl -fsSL https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.sh | sudo bash
```

### 2. 静默安装管理命令与官方最新核心（适合服务器自动化）

```bash
curl -fsSL https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.sh \
  | sudo bash -s -- --with-core --no-menu
```

### 3. 使用 GitHub 镜像加速安装（可选）

```bash
curl -fsSL https://raw.githubusercontent.com/jimzeng99-cyber/easytier-installer/main/install.sh \
  | sudo bash -s -- --proxy https://ghfast.top --with-core
```

安装完成后，系统会注册全局快捷命令 `et`（及大写别名 `ET`），普通用户直接运行 `et` 时会自动通过 `sudo` 提权。

---

## 使用说明 / Usage

### 交互式控制台

```bash
et
```

通过数字菜单即可完成：**安装/升级核心**、**向导式配置组网**、**启停服务与开机自启**、**查看对等节点与路由表**、**查看/编辑 `config.toml`**、**追踪运行日志**及**彻底卸载**。

### CLI 命令行速查

| 命令 | 说明 |
| --- | --- |
| `et install [--version v2.7.2]` | 安装或升级官方 EasyTier 核心组件（默认拉取最新版） |
| `et setup` | 启动交互式组网配置向导并自动启动服务 |
| `et start` / `et stop` / `et restart` | 启动 / 停止 / 重启 EasyTier 系统服务 |
| `et enable` / `et disable` | 开启 / 关闭开机自启 |
| `et status` | 查看系统守护进程运行状态 |
| `et peers` / `et routes` / `et node` | 查询已连接对等节点、路由表与本机节点状态 |
| `et config [show\|edit\|path]` | 查看内容、调用编辑器修改或打印配置文件路径 |
| `et logs [-f]` | 查看服务运行日志（加 `-f` 实时跟随输出） |
| `et proxy [<URL>\|--clear]` | 设置或清除 GitHub 下载加速镜像前缀 |
| `et self-update` | 在线更新 `et` 管理脚本自身 |
| `et uninstall [--yes]` | 停止服务并彻底清理二进制、配置文件及快捷命令 |

### 非交互式快速组网示例 / Non-Interactive Setup Examples

**场景 A：使用 DHCP 与对端节点快速加入私有网络**

```bash
sudo et setup \
  --name "team-mesh" \
  --secret "YourStrongSecret2026!" \
  --dhcp \
  --peer "tcp://203.0.113.10:11010" \
  --private-mode \
  --latency-first
```

**场景 B：配置固定虚拟 IP 并共享本地子网（子网代理）**

```bash
sudo et setup \
  --name "team-mesh" \
  --secret "YourStrongSecret2026!" \
  --ipv4 "10.144.144.2/24" \
  --hostname "office-gateway" \
  --peer "udp://203.0.113.10:11010" \
  --subnet "192.168.10.0/24" \
  --private-mode
```

**场景 C：IPv6 双栈纯中继 / SOCKS5 出口服务端（不分配虚拟 IPv4）**

```bash
sudo et setup \
  --name "team-mesh" \
  --secret "YourStrongSecret2026!" \
  --no-ipv4 \
  --ipv6 \
  --protocol udp \
  --socks5 7890 \
  --latency-first
```

其他节点可直接通过 IPv6 对端地址接入该节点（如 `--peer "udp://[2408:xxxx::1]:11010"`）。

---

## 目录与文件路径 / File Locations

| 组件 | Linux (`systemd` / `OpenRC`) | macOS (`launchd`) |
| --- | --- | --- |
| 核心二进制 | `/opt/easytier/bin/easytier-{core,cli}` | `/opt/easytier/bin/easytier-{core,cli}` |
| 全局快捷命令 | `/usr/local/bin/{et,ET,easytier-core,easytier-cli}` | `/usr/local/bin/{et,ET,easytier-core,easytier-cli}` |
| 管理主程序 | `/usr/local/sbin/easytier-manager.sh` | `/usr/local/sbin/easytier-manager.sh` |
| 组网配置文件 | `/etc/easytier/config.toml` | `/usr/local/etc/easytier/config.toml` |
| 服务定义文件 | `/etc/systemd/system/easytier.service` 或 `/etc/init.d/easytier` | `/Library/LaunchDaemons/io.easytier.core.plist` |
| 运行日志目录 | `journalctl -u easytier` 或 `/var/log/easytier/` | `/var/log/easytier/` |

---

## 本地测试 / Running Tests

仓库内置无特权沙盒自检脚本，兼容 macOS 默认 Bash 3.2 与 Linux Bash 4/5：

```bash
bash tests/run_tests.sh
```

---

## 开源许可 / License

本项目基于 [MIT License](./LICENSE) 开源。上游核心组件 [EasyTier](https://github.com/EasyTier/EasyTier) 遵循其官方开源许可证（LGPL-3.0）。
