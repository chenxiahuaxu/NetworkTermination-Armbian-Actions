# NetworkTermination Armbian Actions

> *「把 NetworkTermination 盒子要的 Armbian 镜像和线刷包交给云端编译，本地只需要一个浏览器。」*

[![Build](https://img.shields.io/github/actions/workflow/status/chenxiahuaxu/NetworkTermination-Armbian-Actions/build.yml?label=build)](https://github.com/chenxiahuaxu/NetworkTermination-Armbian-Actions/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/chenxiahuaxu/NetworkTermination-Armbian-Actions?label=release)](https://github.com/chenxiahuaxu/NetworkTermination-Armbian-Actions/releases)
[![Downloads](https://img.shields.io/github/downloads/chenxiahuaxu/NetworkTermination-Armbian-Actions/total?label=downloads)](https://github.com/chenxiahuaxu/NetworkTermination-Armbian-Actions/releases)
[![Last commit](https://img.shields.io/github/last-commit/chenxiahuaxu/NetworkTermination-Armbian-Actions?label=last%20commit)](https://github.com/chenxiahuaxu/NetworkTermination-Armbian-Actions/commits/main)<br>
[![Stars](https://img.shields.io/github/stars/chenxiahuaxu/NetworkTermination-Armbian-Actions?label=stars)](https://github.com/chenxiahuaxu/NetworkTermination-Armbian-Actions/stargazers)
[![Forks](https://img.shields.io/github/forks/chenxiahuaxu/NetworkTermination-Armbian-Actions?label=forks)](https://github.com/chenxiahuaxu/NetworkTermination-Armbian-Actions/forks)
[![Issues](https://img.shields.io/github/issues/chenxiahuaxu/NetworkTermination-Armbian-Actions?label=issues)](https://github.com/chenxiahuaxu/NetworkTermination-Armbian-Actions/issues)
[![Contributors](https://img.shields.io/github/contributors/chenxiahuaxu/NetworkTermination-Armbian-Actions?label=contributors)](https://github.com/chenxiahuaxu/NetworkTermination-Armbian-Actions/graphs/contributors)

**为 NetworkTermination（Amlogic S905W，p212 1G 版型）构建 Armbian 镜像与 Amlogic USB 线刷包。**

[产物](#产物) · [快速开始](#快速开始) · [输入项](#输入项) · [刷机](#刷机) · [镜像特性](#镜像特性) · [适配范围](#适配范围)

---

## 产物

`output/images/`：

| 文件 | 用途 |
| --- | --- |
| `*.img` / `*.img.xz` | U 盘/SD 启动镜像；`compress` 含 `xz` 时生成压缩包 |
| `*.img.sha` / `*.img.xz.sha` | 镜像 SHA256 校验 |
| `*.img.txt` | 镜像元数据 |
| `*.burn.img` | Amlogic USB Burning Tool 线刷包，写入编译出的 U-Boot 容器、环境与分区布局 |
| `*.burn.img.sha` | 线刷包 SHA256 校验 |

手动构建编译所选的一个组合并上传 artifact；定时构建把 6 个 release × 3 个 image × 2 个 branch 共 36 个组合全部编译，上传 artifact 并合并发布成一个 Release（tag `networktermination-<日期>`）；推送构建只验证能否编译。压缩后仍超过 1900 MiB 的文件不进 Release，改从该次运行的 artifact 取。构建失败时上传 `output/logs` 与 `output/info`。

## 快速开始

1. Fork 本仓库，或把代码推到自己的 GitHub 仓库。
2. 打开 **Actions** → **Build NetworkTermination Armbian** → **Run workflow**。
3. 选择 `image` 与 `release`，运行。
4. 构建结束后，在 Releases 或本次运行的 Artifacts 里下载镜像。

默认值：`minimal-cli` + `debian-trixie` + `current`，对应一个精简命令行的 Debian 13 镜像。

## 输入项

| 输入 | 默认 | 说明 |
| --- | --- | --- |
| `image` | `minimal-cli` | `minimal-cli`、`cli`、`cinnamon` |
| `release` | `debian-trixie` | `debian-bookworm`、`debian-trixie`、`debian-forky`、`debian-sid`、`ubuntu-resolute`、`ubuntu-noble` |
| `branch` | `current` | `current`（内核 6.18）、`edge`（内核 7.3） |
| `armbian_ref` | `main` | armbian/build 的分支、标签或提交，建议固定用于复现 |
| `compress` | `sha,xz` | 传给 `COMPRESS_OUTPUTIMAGE` |

构建统一带 `EXPERT=yes`，`debian-bookworm`、`debian-forky`、`debian-sid` 这类 csc release 也能直接选；已 eos 的 release（`debian-bullseye`、`ubuntu-jammy` 等）不再提供。

`image` 对应的构建参数：

| image | BUILD_MINIMAL | BUILD_DESKTOP |
| --- | --- | --- |
| `minimal-cli` | `yes` | `no` |
| `cli` | `no` | `no` |
| `cinnamon` | `no` | `cinnamon` |

构建由三种方式触发：

- 手动：Actions 页面 **Run workflow**，编译所选的一个组合，上传 artifact，不发 Release
- 推送：`main` 分支改动 `config/`、`extensions/`、`patch/`、`userpatches/` 或工作流文件，只做编译验证，不传 artifact、不发 Release
- 定时：每月 1 日和 15 日 18:30 UTC，全量编译 36 个组合，发布一个 Release

## 刷机

**线刷（推荐）**

1. USB Burning Tool 导入 `*.burn.img`。
2. 勾选“擦除 flash”，不勾“擦除 bootloader”。
3. HDMI 口插短接神器，双公头 USB 线连接盒子外侧 USB2 口和电脑；工具显示“连接成功”。
4. 烧录完成后自动重启，直接进入 eMMC 上的 Armbian。

**U 盘/SD 启动**

用 balenaEtcher 或 `dd` 写入 `*.img` 或 `*.img.xz`，插到盒子上电启动。
系统起来后可运行 `armbian-install-emmc`，把当前系统写入 eMMC。

## 镜像特性

- 内核：meson64 `current`（6.18）或 `edge`（7.3）。
- 网络：没有烧录原厂 MAC 的盒子，MAC 由 eMMC CID 派生，唯一且重刷不变。
- 启动：U-Boot 由 BayLibre 的 Amlogic 厂商分支（`buildroot-openlinux-4.9-g12a-201904`）编译，BL2/BL30/BL31 沿用原厂容器；线刷包写入这个 U-Boot 容器、环境和分区布局，U 盘镜像不碰 bootloader。
- 安装：自带 `armbian-install-emmc`，`armbian-config` 的安装菜单已指向它。
- 线刷包与 U 盘镜像同源，只差布局和引导方式。

## 适配范围

- HDMI
- 以太网
- USB
- 状态灯
