#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# AX9000 Full-NSS 编译入口（完整编译与极速重打包已合并为一个脚本）
# 各步骤逻辑都在 script/steps/ 中；本脚本只负责参数映射与顺序调度（全程串行）。
# 步骤间通过 $AX9000_STATE_FILE 传递运行期变量；日志统一落在 logs/。
#
# 用法:
#   ./script/build.sh                    # 完整编译（默认不做末尾极速重打包）
#   ./script/build.sh --full             # 完整编译 + 末尾极速重打包
#   ./script/build.sh --fast             # 仅极速重打包（ImageBuilder，约 3 分钟，不重编内核）
#   ./script/build.sh --fast --download  # 快速模式：本地没有 ImageBuilder 时从 Releases 下载
#   ./script/build.sh --fast --ib <tar.zst>       # 快速模式：指定 ImageBuilder 压缩包
#   ./script/build.sh --fast --ib-dir <dir>       # 快速模式：指定已解压的 ImageBuilder 目录（可复用）
#   ./script/build.sh --fast --ib-release <tag>   # 快速模式：指定从哪个 Release 下载
#   ./script/build.sh --fast --gately-tag <tag>   # 快速模式：锁定 Gately 版本（默认自动拉最新）
#   ./script/build.sh --fast --momo-tag <tag>     # 快速模式：锁定 momo 版本（默认自动拉最新）
#   ./script/build.sh --fast --remote-packages    # 快速模式：允许从官方 snapshots 拉取额外包
#   ./script/build.sh --fast --extra-packages "tailscale -luci-app-vsftpd"  # 快速模式：临时增删包
#   ./script/build.sh --fast --keep-work          # 快速模式：保留解压出的临时 ImageBuilder 目录
#   ./script/build.sh --clean            # 编译前 make clean
#   ./script/build.sh --skip-feeds       # 跳过 feeds update/install
#   ./script/build.sh --skip-packages    # 跳过第三方包/补丁处理
#   ./script/build.sh --defconfig-only   # 到 defconfig+审计为止，不编译
#   ./script/build.sh --keep-config      # 保留现有 .config（追加而非重建）
#   ./script/build.sh --skip-update-source   # 复用现有 wrt/ 源码树
#   ./script/build.sh --skip-clean-source   # 复用源码树时不清理本地改动
#   ./script/build.sh --force            # 强制重置源码树到远端最新
#   Gately / momo 是否集成由 .env 中 INCLUDE_GATELY / INCLUDE_MOMO 决定（1=集成，0=跳过，默认都集成）
#   ./script/build.sh --help

set -euo pipefail

STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/steps" && pwd)"
# shellcheck source=common.sh
source "$STEP_DIR/../common.sh"
load_env_file

usage() {
	sed -n '/^# 用法:/,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' | sed '$d'
}

need_arg() { [ "$#" -ge 2 ] || { echo "$1 需要一个参数" >&2; exit 1; }; }

FAST=0
FULL=0
while [ $# -gt 0 ]; do
	case "$1" in
		--fast)               FAST=1; shift ;;
		--full)               FULL=1; shift ;;
		--clean)              export DO_CLEAN=1; shift ;;
		--skip-feeds)         export SKIP_FEEDS=1; shift ;;
		--skip-packages)      export SKIP_PACKAGES=1; shift ;;
		--defconfig-only)     export DEFCONFIG_ONLY=1; shift ;;
		--keep-config)        export KEEP_CONFIG=1; shift ;;
		--skip-update-source) export SKIP_UPDATE_SOURCE=1; shift ;;
		--skip-clean-source)  export SKIP_CLEAN_SOURCE=1; shift ;;
		--force)              export FORCE=1; shift ;;
		--ib)                 need_arg "$@"; export IB_ARCHIVE="$2"; shift 2 ;;
		--ib-dir)             need_arg "$@"; export IB_DIR="$2"; shift 2 ;;
		--ib-release)         need_arg "$@"; export IB_RELEASE="$2" DOWNLOAD_IB=1; shift 2 ;;
		--download)           export DOWNLOAD_IB=1; shift ;;
		--gately-tag)         need_arg "$@"; export GATELY_TAG="$2"; shift 2 ;;
		--momo-tag)           need_arg "$@"; export MOMO_TAG="$2"; shift 2 ;;
		--remote-packages)    export ALLOW_REMOTE_PACKAGES=1; shift ;;
		--extra-packages)     need_arg "$@"; export EXTRA_PACKAGES="$2"; shift 2 ;;
		--keep-work)          export KEEP_WORK=1; shift ;;
		-h|--help)            usage; exit 0 ;;
		*) printf '未知参数：%s（用 --help 查看用法）\n' "$1" >&2; exit 1 ;;
	esac
done

run_step() {
	local script="$STEP_DIR/$1"
	log "══▶ 步骤：$1"
	bash "$script"
	state_load
}

# ---------------------------------------------------------------------------
# 快速模式（--fast）：基础检查 + 10_repack，复现 CI 工作流 B
# ---------------------------------------------------------------------------
if [ "$FAST" -eq 1 ]; then
	if [ "$FULL" -eq 1 ]; then
		echo "--fast 与 --full 互斥（--fast 只做重打包，--full 走完整链路）" >&2
		exit 1
	fi
	run_step 00_check.sh
	run_step 10_repack.sh
	log "极速重打包流程结束。日志目录：$LOG_DIR"
	exit 0
fi

# ---------------------------------------------------------------------------
# 完整链路（全程串行）：00 → 01 → 02 → 03 → 04 → 05 → 06 → 07 → 08 → 09 → 10
# ---------------------------------------------------------------------------
run_step 00_check.sh
run_step 01_source.sh
run_step 02_feeds.sh
run_step 03_packages.sh
run_step 04_config.sh
run_step 05_download.sh
run_step 06_host.sh
run_step 07_defconfig.sh

if [ "${DEFCONFIG_ONLY:-0}" -eq 1 ]; then
	log "已指定 DEFCONFIG_ONLY：defconfig 与审计完成，跳过编译与重打包"
	exit 0
fi

run_step 08_compile.sh
run_step 09_collect.sh

if [ "$FULL" -eq 1 ]; then
	run_step 10_repack.sh
else
	log "未指定 --full：跳过极速重打包（用 --full 走完整链路，或单独运行 --fast）"
fi

log "完整流程结束。日志目录：$LOG_DIR"