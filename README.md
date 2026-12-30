# 小米 AX9000 满血双核 NSS ImmortalWrt 云编译工程

专为 **刷入不死 Web U-Boot（`0:mibib` 232MB 大分区）的小米 AX9000** 定制的 GitHub Actions 自动化云编译仓库。

## 1. 核心特性与满血 NSS 能力清单

基于 `VIKINGYFY/immortalwrt` (`main` 分支，Linux 6.18 + Qualcomm QSDK NSS 12.5/13.1)，开启了 IPQ8072A 双核 NPU 的**全部硬件卸载能力**：

| 模块类别 | 包含驱动 / 组件 | 作用说明 |
| :--- | :--- | :--- |
| **双核 NSS 固件** | `nss-firmware` (`qca-nss0/1-retail.bin`) | 激活高通 IPQ8072A 两颗独立 1.7GHz NSS 网络协处理器核心 |
| **L2/L3 路由与 NAT** | `kmod-qca-nss-dp` + `kmod-qca-nss-drv` + `kmod-qca-nss-ecm` | IPv4 / IPv6 线速路由转发、NAT 硬件加速（2.5G 跑满 CPU 近 0% 占用） |
| **Wi-Fi 硬件卸载** | `CONFIG_ATH11K_NSS_SUPPORT=y` + `wifi-meshmgr` + 三频漫游补丁 | 2.4G / 5.2G / 5.8G (QCN9074 160MHz) 无线流量直通 NSS，含跨频段漫游防断流补丁 |
| **PPPoE / 网桥 / VLAN** | `pppoe` / `bridge-mgr` / `vlan-mgr` / `lag-mgr` | 光猫桥接路由器 PPPoE 拨号、VLAN 划分、链路聚合全部走 NSS 硬加速 |
| **NSS 硬件流控 (SQM)** | `kmod-qca-nss-drv-qdisc` + `igs` + `sqm-scripts-nss` | 支持在 LuCI → SQM QoS 中启用 NSS 硬件流控（队列规则选 `fq_codel`、脚本选 `nss-zk.qos`，整形由 `nssfq_codel` 在 NPU 硬件执行），千兆以上带宽抗 Bufferbloat 不降速 |
| **硬件加密引擎** | `nss-eip-firmware` + `kmod-qca-nss-crypto` | 激活高通 EIP-197 硬件加密卸载引擎 |
| **组播与隧道协议** | `kmod-qca-mcs` / `gre` / `vxlanmgr` / `l2tpv2` / `map-t` / `tun6rd` | IPTV 组播侦听加速及各类 IPv4/IPv6 隧道硬件卸载 |
| **AX9000 专属硬件** | `kmod-hwmon-emc2305` + `qcn9074-ddwrt` + `ipq-wifi-xiaomi_ax9000` | 原生驱动 AX9000 顶部散热风扇 PWM 温控，完整驱动四张无线网卡 |
| **内置常用插件** | `OpenClash` (已内置 arm64 Mihomo 内核)、`SmartDNS`、`ddns-go`、`acme`、`Bootstrap` 主题、`SQM`、`UPnP`、`udpxy`、`WOL`、`Dawn` 等 | 对齐现有路由器插件习惯，刷完开箱即用 |
| **Gately 网关** | `gately` + `luci-app-gately`（极速重打包自动注入）、`kmod-wireguard` | 单二进制 Web 网关：反代/自动 HTTPS/DDNS/NAT 穿透/WAF/组网，WireGuard 走内核模式 |
| **momo 透明代理** | `momo` + `luci-app-momo` + `sing-box`（极速重打包自动注入） | 基于 sing-box 的透明代理插件：tproxy/tun/mixed 入站、fake-ip、分流规则、LuCI 管理界面 |
| **honk eBPF 透明代理** | `honk` + `luci-app-honk` + `honk-geodata`（极速重打包自动注入） | eBPF 透明代理引擎（要求内核 ≥6.12 与内核自带 BTF，本项目 6.18.55 满足），内嵌 doona Web UI，LuCI 管理；与 momo/Gately 路由需自行分配 |

---

## 2. 怎么触发云编译？（双工作流设计）

仓库现已配置 **「完整源码编译」+「3 分钟极速重打包」** 双工作流：

### 工作流 A：`Build AX9000 Full-NSS ImmortalWrt`（完整编译 & 更新内核底座）
- **适用场景**：首次构建、跟进上游最新内核/NSS 驱动更新、或修改底层内核补丁。
- **耗时**：首次冷启动约 60~90 分钟；后续命中 `ccache` + 工具链缓存约 **20~35 分钟**。
- **产出**：除了立即可刷的 `.ubi` / `.bin` 固件外，还会自动生成一份打包好所有满血 NSS 内核模块的专属 **`immortalwrt-imagebuilder-*.tar.zst`** 发到 Releases，供工作流 B 极速调用。

### 工作流 B：`Fast Repack AX9000 (3-Min ImageBuilder)`（日常增删插件 / 改预置文件）
- **适用场景**：**不换内核**，只想日常增减插件（直接改 `Config/AX9000-NSS.txt` 或在运行弹窗 `EXTRA_PACKAGES` 填入如 `tailscale luci-app-samba4 -luci-app-vsftpd`）、更新 `Files/` 下的预置文件或修改默认后台 IP。
- **耗时**：**仅需 2 ~ 3 分钟**即出新固件并自动发版到 Releases！（注：需等有带 `imagebuilder` 产物的完整编译完成后即可永久复用该底座）。
- > 默认只使用完整编译底座自带的包（与内核完全同源）；若 `EXTRA_PACKAGES` 要加入底座没编译过的包（如 `tailscale`），请把工作流入参 `ALLOW_REMOTE_PACKAGES` 设为 `true` 以从官方 snapshots 拉取（会卸载 `CONFIG_IB_STANDALONE`，可能升级覆盖本地同版本软件包，谨慎使用；默认 `false`）。

---

## 3. 产物说明与刷入方式（⚠️ 认准 `-stock`）

编译完成后在仓库 **Releases** 页面下载：

1. **首次从旧版 `23.05` 跨架构刷入（最推荐）**：
   - 下载：`*-qualcommax-ipq807x-xiaomi_ax9000-stock-squashfs-factory.ubi`
   - 刷法：路由器断电 ➔ 按住 `Reset` 键不放插电，等待指示灯闪烁松开 ➔ 电脑网线接 LAN 口，设静态 IP `192.168.1.2` 访问 `http://192.168.1.1` 进入不死 U-Boot Web 页面 ➔ 上传该 `.ubi` 文件刷入 ➔ 重启后直接访问 `http://192.168.31.1`。
2. **日后同分支日常更新**：
   - 下载：`*-qualcommax-ipq807x-xiaomi_ax9000-stock-squashfs-sysupgrade.bin`
   - 刷法：直接在 LuCI「系统 → 备份与升级」上传升级（可勾选保留配置）。
3. **离线内核模块包**：
   - `ax9000-matching-packages-*.tar.zst`：保存了与当次编译内核 `vermagic` 100% 匹配的所有软件包与 `kmod`，留档备用。

---

## 4. 刷完后如何验证满血 NSS 已生效 & 调优技巧

SSH 登录 `root@192.168.31.1` 后可执行：

```bash
# 1. 查看双核 NSS 固件加载与频率
dmesg | grep -iE "nss-driver|ath11k.*nss"

# 2. 查看 NSS 实时硬件加速统计（包括 ipv4/ipv6/pppoe/wifi 卸载包数）
nss_stats

# 3. 查看 ECM 硬件加速连接表状态
/etc/init.d/qca-nss-ecm status
```

- **开启 NSS 硬件 SQM 流控（可选）**：进入 LuCI → `网络` → `SQM QoS` 添加实例。NSS 硬件 SQM 只有 fq_codel 一种实现，以下是唯一受支持的配置组合：
  - **接口**：选择以太网适配器（如 `wan` 或 `eth1`），**不要**选择 `pppoe-wan` 隧道接口——绑错接口会导致 NSS 固件命令无响应（每条 tc 命令阻塞最长 10 秒），LuCI 管理页卡死约 10 分钟且所绑接口断流；
  - **队列规则（Queue Discipline）**：必须选 `fq_codel`。NSS 没有 cake/pie 实现，`nss-zk.qos` 脚本会直接拒绝 cake；社区实测 cake 组合会导致所绑接口流量黑洞；
  - **队列设置脚本（Queue setup script）**：选 `nss-zk.qos`（本仓库的 `sqm-scripts-nss` 包只安装了该脚本，不存在 `nss.qos`）；
  - **速度**：单位为 kbit，填实际线路速率的 ~95%（如 1000M 宽带填 `950000`）；
  - **PPPoE 拨号用户**：脚本将 overhead 硬编码为 18 字节，对 PPPoE 偏小，建议在实例「高级选项」中填 `overhead 32`（社区 fork 实测 32–36），否则限速会略微偏高；
  - **已知限制**：不支持流量分类 / DSCP 标记 / ECN 标记（NSS 驱动限制）；路由器重启后 `sqm` 服务可能不自启，可在「系统 → 启动 → 本地启动脚本」加入 `sh -c 'sleep 15 && /etc/init.d/sqm start' &` 兜底。
- **OpenClash 与 NSS 共存建议**：OpenClash 推荐使用 **Fake-IP (增强) + TUN 模式（或 Meta 内核混合模式）**；国内直连流量、BT/PT、IPv6 及局域网内网互访会自动走 NSS 硬件加速，代理流量走 Mihomo 内核，兼顾跑满宽带与科学分流。

---

## 5. 如何自定义增删插件？

- 编辑 [`Config/AX9000-NSS.txt`](./Config/AX9000-NSS.txt)：新增 `CONFIG_PACKAGE_luci-app-xxx=y` 或注释掉不需要的包，提交 `git push` 后在 Actions 点击运行即可。
- 如需引入新的 GitHub 第三方仓库插件，在 [`script/steps/03_packages.sh`](./script/steps/03_packages.sh) 中添加一行 `UPDATE_PACKAGE` 即可。
- **Gately**：`Fast Repack AX9000` 工作流默认自动拉取 [wangwanjie/gately](https://github.com/wangwanjie/gately) 最新 Release 的 `gately_*_openwrt_arm64.apk` 与 `luci-app-gately_*_openwrt_all.apk`，放入 ImageBuilder 本地包仓库并安装进固件（工作流入参 `INCLUDE_GATELY` 可关闭）。其他离线预编译 `.apk`/`.ipk` 放到仓库 `Packages/` 目录也会自动合入。
- **momo**：极速重打包默认自动拉取 [nikkinikki-org/OpenWrt-momo](https://github.com/nikkinikki-org/OpenWrt-momo) 最新 Release 的 `momo_aarch64_cortex-a53-SNAPSHOT.tar.gz`（含 `momo`、`luci-app-momo`、`luci-i18n-momo-zh-cn`）及 snapshots 源的 `sing-box` apk，一并打进固件（在 `.env` 中设 `INCLUDE_MOMO=0` 可关闭）。
- **honk**：极速重打包默认自动从 [openwrt.daeuniverse.org](https://openwrt.daeuniverse.org)（daeuniverse 官方 OpenWrt 软件源，25.12 分支）拉取 `honk`、`luci-app-honk`、`luci-lib-daeuniverse`、`luci-i18n-daeuniverse-zh-cn`、`honk-geodata`、`vmlinux-btf-builtin` 等 apk，另从 ImmortalWrt snapshots 源补拉 `flock`（base feed）、`coreutils`、`coreutils-timeout`、`v2ray-geoip`、`v2ray-geosite` 依赖，一并打进固件（在 `.env` 中设 `INCLUDE_HONK=0` 可关闭）。honk 为 eBPF 透明代理，要求内核 ≥6.12 且内核自带 BTF——本项目内核 6.18.55 已开启 `CONFIG_DEBUG_INFO_BTF`，满足条件。
- **WireGuard 内核模式**：`Config/AX9000-NSS.txt` 已开启 `CONFIG_PACKAGE_kmod-wireguard=y`，供 Gately 内置 WireGuard 创建内核网卡（不开则自动回退内嵌 `wireguard-go`，依赖 `/dev/net/tun`）；`luci-proto-wireguard` 是 LuCI/netifd 原生 WireGuard 配置页，Gately 不需要，已明确关闭。
- ⚠️ `kmod-wireguard` 属于内核模块，必须在 `Config/AX9000-NSS.txt` 中保持开启并跑一次「完整编译」生成带它的专属 ImageBuilder，之后的极速重打包才会包含它（远程 snapshots 的 kmod 与自定义内核 vermagic 不匹配）；完整编译产出的固件不含 Gately，使用极速重打包产物即可。

---

## 6. 本地编译（不用 GitHub Actions）

编译链路被拆分为独立子脚本 `script/steps/00~11`，本地与 CI **共用同一套步骤脚本**：

- 入口脚本 2 个：[`script/build.sh`](./script/build.sh)（默认完整编译；`--full` 末尾追加极速重打包；`--fast` 只做极速重打包）、[`script/clean.sh`](./script/clean.sh)（清理），公共逻辑在 [`script/common.sh`](./script/common.sh)，共享下载逻辑在 [`script/downloads.sh`](./script/downloads.sh)
- `build.sh` 在本地复现与工作流 A 完全一致的编译链路（全程串行），并会**根据 `Config/AX9000-NSS.txt` 的实际开关**决定是否预下载 mihomo 内核与 SmartDNS UI
- VS Code 用户可直接使用「运行任务」（`.vscode/tasks.json`）：`AX9000: 完整构建 + 快速构建`、`AX9000: 仅构建`、`AX9000: 快速构建`、`AX9000: 清理`（均直接调用入口脚本，串行执行）

### 6.1 环境准备

```bash
sudo apt-get update && sudo apt-get install -y \
  bc bison build-essential bzip2 ca-certificates ccache clang cmake cpio curl \
  device-tree-compiler dos2unix file flex g++-multilib gawk gcc-multilib \
  gettext git gperf jq libbpf-dev libclang-dev libdw-dev libelf-dev libfuse-dev \
  libncurses-dev libssl-dev libtool-bin libzstd-dev lld llvm ninja-build patch \
  perl pkgconf python3 python3-cryptography python3-dev python3-packaging \
  python3-pyelftools python3-setuptools qemu-utils rsync swig texinfo unzip \
  wget xsltproc xz-utils zlib1g-dev zstd
```

- **磁盘**：建议 ≥ 40GB 可用空间（源码 + `build_dir` + `dl` + `bin`）
- **内存**：建议 ≥ 8GB；开启 BTF（`pahole`）后构建内存占用会明显上升
- **源码位置**：脚本默认使用仓库下的 `wrt/` 目录，**无需你手动 clone**：
  - 目录不存在：自动 `git clone --depth=1 --single-branch` 拉取 `WRT_REPO` 的 `WRT_BRANCH`
  - 目录已存在且含 `Makefile`：**默认会强制同步到远端最新**（`git fetch` + `git reset --hard`），并执行 `git clean -ffd` 清掉未跟踪的第三方包等残留（想跳过用 `--skip-clean-source`）
  - 想跳过同步、直接复用已有源码：加 `--skip-update-source`
  - 目录存在但不是有效源码（缺 `Makefile`）：会提示你先 `mv wrt wrt.bak` 再重试

```bash
# 仅作参考，脚本会自动完成，无需手工执行
git clone --depth=1 --single-branch --branch main \
  https://github.com/VIKINGYFY/immortalwrt.git wrt
```

### 6.2 常用命令

| 命令 | 说明 |
| :--- | :--- |
| `./script/build.sh --defconfig-only` | 只生成并审计 `.config`，几分钟内完成，适合改完配置先预检 |
| `./script/build.sh` | 完整编译（首次约 1.5~3 小时，视 CPU 与缓存而定），不做末尾重打包 |
| `./script/build.sh --skip-feeds` | 跳过 `feeds update/install`（feeds 已就绪时增量重编） |
| `./script/build.sh --skip-packages` | 跳过第三方包克隆与目标补丁 |
| `./script/build.sh --clean` | 编译前执行 `make clean` |
| `./script/build.sh --keep-config` | 保留已有 `.config`，仅追加 `Config/AX9000-NSS.txt` |
| `./script/build.sh --skip-update-source` | 复用已有 `wrt/`，仅在缺失时拉取（默认行为是强制同步远端最新） |
| `./script/build.sh --skip-clean-source` | 跳过源码树重置（默认每次构建都会 `git reset --hard` + `clean -fd`） |
| `./script/build.sh --force` | 彻底重置：删除 `.cache` 与整个 `wrt/`，重新拉取源码后全量编译（耗时最久） |
| `./script/build.sh --full` | 完整编译 + 末尾自动极速重打包（打包并集成 Gately / momo / honk）；默认无参数只完整编译 |
| `.env` 中 `INCLUDE_GATELY=0` / `INCLUDE_MOMO=0` / `INCLUDE_HONK=0` | 极速重打包时不集成 Gately / momo（sing-box 透明代理）/ honk（eBPF 透明代理），默认都集成 |
| `./script/build.sh --help` | 查看全部参数 |
| `./script/build.sh --fast` | 仅极速重打包（见 6.8，支持 `--ib` / `--ib-dir` / `--download` / `--gately-tag` / `--momo-tag` 等旗标） |
| `./script/clean.sh` | 清理本地编译生成物（见 6.9，支持 `--keep-source` / `--keep-cache` / `--dry-run`） |

### 6.3 环境变量

| 变量 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `JOBS` | `nproc` | 并行编译数；8GB 内存建议 4~6 |
| `WRT_IP` | `192.168.31.1` | 默认后台管理 IP |
| `WRT_NETMASK` | `255.255.255.0` | 默认 LAN 子网掩码 |
| `WRT_NAME` | `ABC` | 默认主机名 |
| `WRT_REPO` | `https://github.com/VIKINGYFY/immortalwrt.git` | 源码仓库地址（`wrt/` 不存在时自动 clone） |
| `WRT_BRANCH` | `main` | 源码分支 |
| `OUT_DIR` | 桌面 `ax9000_firmware/`，无桌面则 `<仓库根>/ax9000_firmware/` | 编译产物收集目录（WSL 下若存在 Windows 桌面会自动落到 `<桌面>/ax9000_firmware/`） |
| `ENV_FILE` | `<仓库根>/.env` | 变量文件路径（存在时自动加载） |

示例：

```bash
JOBS=6 WRT_IP=192.168.31.1 WRT_NAME=ABC ./script/build.sh
```

也可以把常用配置写进仓库根的 `.env`（已被 `.gitignore` 忽略），以后直接运行脚本即可；**已存在的环境变量优先**，`.env` 不会覆盖它们：

```bash
# <仓库根>/.env
JOBS=6
WRT_IP=192.168.31.1
WRT_NETMASK=255.255.255.0
WRT_NAME=ABC
OUT_DIR=/mnt/d/firmware
```

### 6.4 脚本做了什么（与 CI 对照）

本地与 CI 共用 `script/steps/` 下的同一套步骤脚本，CI 只是按顺序调用它们并把 Release/Artifact 上传等专属逻辑留在 workflow YAML 中：

| 步骤脚本 | 动作 |
| :--- | :--- |
| `00_check.sh` | 依赖自检 + 打印 apt 安装命令 |
| `01_source.sh` | clone / 同步 `wrt/` 源码树 |
| `02_feeds.sh` | `./scripts/feeds update -a && ./scripts/feeds install -a` |
| `03_packages.sh` | 幂等检测后克隆第三方包并应用目标补丁 |
| `04_config.sh` | 定制 `.config`（IP/主机名/无线国家码/状态页标识） |
| `05_download.sh` ∥ `06_host.sh` | 条件下载 mihomo / SmartDNS UI（可与主机构建链准备并行） |
| `07_defconfig.sh` | 主机构建链准备 + Rust 预置工具链（失败自动回退源码编译）+ `make defconfig` + 审计 |
| `08_compile.sh` | `make download` → `make -j`（失败自动降级 `-j1 V=s`） |
| `09_collect.sh` | 硬链接收集产物到输出目录 |
| `10_repack.sh` | 极速重打包：用专属 ImageBuilder 叠加 `Packages/` 预编译包并自动拉取最新 Gately / momo |
| `11_clean.sh` | 一键清理生成物 |

> 步骤间通过 `.cache/build-state.env` 传递内核版本、包列表等状态；CI 在每步后把该文件追加进 `$GITHUB_ENV` 供后续步骤与发版文案使用。

### 6.5 条件下载规则

| 组件 | 下载条件 | 落地路径 |
| :--- | :--- | :--- |
| mihomo（Meta 内核） | `CONFIG_PACKAGE_luci-app-openclash=y` 且 `CONFIG_LUCI_APP_OPENCLASH_INCLUDE_CORE` **未**开启 | `wrt/files/etc/openclash/core/clash_meta` |
| SmartDNS UI | `CONFIG_PACKAGE_luci-app-smartdns=y` 或 `CONFIG_PACKAGE_smartdns=y` | `wrt/files/usr/lib/smartdns/smartdns_ui.so` + `wrt/files/usr/share/smartdns/wwwroot` |

两个组件都已存在时会自动跳过下载；下载失败只告警，不中断编译。

SmartDNS 的地址解析顺序：① 原来的匿名 API；② 若设置了 `GITHUB_TOKEN` 则改用认证 API（配额 5000 次/小时）；③ 前两者都被限流时，降级为解析 `releases/latest` 重定向 + 网页资产列表（不访问 `api.github.com`）。三种方式全部失败会**直接中止构建**，避免产出一个缺少 SmartDNS UI 的固件。云端与本地共用 `script/downloads.sh` 中的同一套降级顺序。

### 6.6 产物与日志

- 编译成功后会用**硬链接**收集到输出目录 `ax9000_firmware/`（不占额外空间，`wrt/bin` 中仍保留原文件，增量重编不会重新打包镜像；跨文件系统时自动回退为复制）：
  - 固件镜像（认准 `-stock` 后缀）
  - ImageBuilder 包（`*imagebuilder*`）
  - `sha256sums` 与 `*.manifest`
- 原始输出目录：`wrt/bin/targets/qualcommax/ipq807x/`
- 可用环境变量 `OUT_DIR` 自定义收集目录；WSL 场景下若检测到 Windows 桌面，会自动落到 `<桌面>/ax9000_firmware/`，无桌面则用 `<仓库根>/ax9000_firmware/`；每次收集完成后终端会**显眼打印产物地址**
- 加 `--full` 时会在完整编译完成后自动运行一次本地极速重打包（见 6.8）：输出目录中的 `*ax9000*` 固件与 `sha256sums` 会替换为**带 Gately 的最终成品**（默认无参数只完整编译，保留原始固件）
- 日志统一落在 `logs/`，每个步骤一个 `logs/<步骤名>-<时间戳>.log`（如 `logs/08-compile-20250212-101500.log`）

### 6.7 常见问题

- **`recursive dependency detected`（qt5 / fwknopd）**：上游 feeds 的既有告警，`make defconfig` 仍会正常写出 `.config`，可忽略。
- **SmartDNS 下载失败（GitHub API 限流）**：脚本已不再依赖匿名 API；若仍失败，可 `export GITHUB_TOKEN=<你的token>` 提升配额，或手动把 `aarch64-linux-all` 包内的 `smartdns_ui.so` 与 `wwwroot/` 分别放到 `wrt/files/usr/lib/smartdns/` 与 `wrt/files/usr/share/smartdns/`。
- **步骤 07 审计报缺少 SmartDNS 预置文件**：SmartDNS 未启用时属预期；脚本会自动创建临时占位通过审计，并在退出时删除，不会进入固件。
- **内存不足 / 编译被 OOM 杀掉**：降低 `JOBS`（如 `JOBS=4`），BTF 的 `pahole` 阶段峰值内存较高。
- **只改了插件配置想快速出固件**：优先用工作流 B（ImageBuilder，2~3 分钟），无需本地全量编译。

### 6.8 本地极速重打包（ImageBuilder，不重编内核）

`build.sh --full` 会在完整编译完成后**自动运行**极速重打包步骤，主要目的就是把不在 OpenWrt feeds 中的 **Gately / momo / honk 自动从 GitHub / 官方软件源拉取最新包并打进固件**。也可以用 `--fast` 单独运行（用本地 ImageBuilder 复用，复现 CI 工作流 B，只换插件/预置文件，几分钟出固件）：

```bash
./script/build.sh --fast                   # 自动用输出目录或 wrt/bin 下最新的满血 NSS ImageBuilder
INCLUDE_GATELY=0 ./script/build.sh --fast  # 本次不集成 Gately（或改 .env）
INCLUDE_MOMO=0 ./script/build.sh --fast    # 本次不集成 momo（或改 .env）
INCLUDE_HONK=0 ./script/build.sh --fast    # 本次不集成 honk（或改 .env）
./script/build.sh --fast --download        # 本地还没有 ImageBuilder 时，从本仓库 Releases 下载
```

| 参数 | 说明 |
| :--- | :--- |
| `--ib <tar.zst>` | 指定 ImageBuilder 压缩包 |
| `--ib-dir <dir>` | 指定已解压的 ImageBuilder 目录（可复用，省去每次解压） |
| `--download` / `--ib-release <tag>` | 本地没有 ImageBuilder 时从 GitHub Releases 下载（`--ib-release` 指定 tag） |
| `.env` 的 `INCLUDE_GATELY` / `INCLUDE_MOMO` / `INCLUDE_HONK` | 设为 0 跳过 Gately / momo / honk 集成（默认 1，都集成） |
| `--gately-tag <tag>` / `--momo-tag <tag>` | 锁定 Gately / momo 版本（默认自动拉最新 Release） |
| `--extra-packages "..."` | 临时增删包，等同 CI 的 `EXTRA_PACKAGES` |
| `--remote-packages` | 允许从官方 snapshots 拉取本地 ImageBuilder 没编译过的额外包（默认关闭，只用本地同源包） |
| `--keep-work` | 保留解压出的临时 ImageBuilder 目录 |

- 与 CI 工作流 B 行为一致：按 `Config/AX9000-NSS.txt` 解析包列表、自动重建 ImageBuilder 的包索引、合入 `Packages/` 下的预编译 `.apk`/`.ipk`、注入 `Files/`、mihomo 内核、SmartDNS UI 与 LAN 默认配置。
- **默认仅使用 ImageBuilder 自带的本地包**（不启用官方 snapshots 源），避免远程较新版本覆盖本地包或引入 kmod vermagic 不匹配；`Config` 中已过时/改名或当前底座尚未编译出的包会被自动剔除并告警（如尚未重新完整编译的 `kmod-wireguard`，此时 Gately WireGuard 自动回退内嵌 `wireguard-go`）。
- Gately / momo / sing-box / honk 的 apk 文件名不是 `name-version.apk` 格式，脚本会以**文件路径**直接传给 `PACKAGES` 安装（否则 apk 目录索引会报 `package mentioned in index not found`）。
- **momo**：从 [nikkinikki-org/OpenWrt-momo](https://github.com/nikkinikki-org/OpenWrt-momo) 最新 Release 拉取 `momo_aarch64_cortex-a53-SNAPSHOT.tar.gz`（含 `momo`、`luci-app-momo`、`luci-i18n-momo-zh-cn` 三个 apk）；其运行必需的 **sing-box ≥1.12**（及其依赖 `libcronet`）官方 feed 不提供，脚本自动从 ImmortalWrt snapshots packages 源拉取最新版 `sing-box-*.apk` 与 `libcronet-*.apk`。其余依赖（`kmod-nft-tproxy`/`kmod-nft-socket`/`kmod-inet-diag`/`kmod-dummy`/`kmod-tun`/`curl`/`ca-bundle`/`ip-full`）完整编译的 ImageBuilder 底座已包含，无需远程拉取。
- **honk**：从 daeuniverse 官方软件源 [openwrt.daeuniverse.org](https://openwrt.daeuniverse.org)（25.12 分支 aarch64_cortex-a53）拉取 `honk`、`luci-app-honk`、`luci-lib-daeuniverse`、`luci-i18n-daeuniverse-zh-cn`、`honk-geodata`、`vmlinux-btf-builtin`；其中 `vmlinux-btf-builtin` 是空包（`PROVIDES: @vmlinux-btf`），仅用于满足 honk 对内核 BTF 虚拟包的依赖——本项目内核 6.18.55 已开启 `CONFIG_DEBUG_INFO_BTF`，BTF 由内核自带，无需额外 BTF 包。另从 ImmortalWrt snapshots 源补拉 ImageBuilder 底座缺失的 `flock`（只在 snapshots 的 base feed 中提供）、`coreutils` 与 `coreutils-timeout`（luci-lib-daeuniverse 依赖）以及 `v2ray-geoip`、`v2ray-geosite`（honk-geodata 依赖）。honk 其余依赖（`libstdcpp`、`kmod-veth`、`kmod-sched-core`、`kmod-sched-bpf`、`kmod-nft-core`、`kmod-nft-queue`、`kmod-nfnetlink-queue`、`kmod-nf-conntrack`）IB 底座均已包含。注意 honk 与 dae 互斥、与 momo/Gately 可共存但默认路由需自行分配；honk 目前为 early alpha。
- Gately 包缓存于 `.cache/gately/<tag>/`，momo 缓存于 `.cache/momo/<tag>/`，sing-box 缓存于 `.cache/sing-box/`，honk 相关包缓存于 `.cache/daeuniverse-pkgs/` 与 `.cache/snapshots-pkgs/`；mihomo / SmartDNS 也使用 `.cache/` 缓存，离线可复用。
- 产物复制到输出目录 `ax9000_firmware/`（只覆盖本次的 `*ax9000*` 与 `sha256sums`，不会删除已有的 ImageBuilder 压缩包）；日志在 `logs/10-repack-*.log`。
- ⚠️ 若 `Config/AX9000-NSS.txt` 开启了 `kmod-wireguard` 而当前 ImageBuilder 底座不含它（还没重新完整编译），脚本会自动临时剔除并警告，Gately 的 WireGuard 回退到内嵌 `wireguard-go`。
- **从 `Files/` 删除的文件仍出现在固件里**：已修复——每次构建会删除并重建 `wrt/files/`（该目录被 `.gitignore` 忽略，纯本地产物），然后只由 `Files/` 填充，不会再残留上一轮的覆盖文件。

### 6.9 清理编译产物

编译/打包会占用大量磁盘（完整编译的源码树、`build_dir`、`staging_dir`、ccache、`dl` 等，动辄 20~30 GB）。用 `script/clean.sh` 一键清理：

```bash
./script/clean.sh                # 删除全部生成物（wrt/、ax9000_firmware/、upload/、logs/、.cache/、.wrt-clone.*）
./script/clean.sh --keep-source  # 保留 wrt/ 源码树与 wrt/dl/，只清构建输出（bin/build_dir/staging_dir/tmp/.ccache/feeds/files/logs/.config* 等）
./script/clean.sh --keep-cache   # 保留 .cache/（mihomo / SmartDNS / Gately 下载缓存）
./script/clean.sh --dry-run      # 只预览将删除的内容和大小，不实际删除
```

- 仓库输入（`Config/`、`Files/`、`Patches/`、`script/`、`.github/`、`README.md`、`.env` 等）**不会被删除**。
- 删除 `wrt/` 后，下次运行 `./script/build.sh` 会自动重新拉取源码与 feeds 并全量编译；也可先 `./script/build.sh --fast --download` 从 Releases 重新拉取 ImageBuilder 快速打包。
