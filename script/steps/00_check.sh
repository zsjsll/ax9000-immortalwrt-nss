#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 00：基础检查 —— 配置文件、基础命令、PATH 清洗、磁盘空间。
# 环境变量：AX9000_ROOT（自动探测）；其余来自 common.sh 默认值 / .env。
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

log "仓库根目录：$AX9000_ROOT"
log "并发编译数：$JOBS"

# ---------------------------------------------------------------------------
# 配置文件检查
# ---------------------------------------------------------------------------
[ -f "$CONFIG_SEED" ] || die "未找到编译配置：$CONFIG_SEED"

# ---------------------------------------------------------------------------
# 基础命令检查
# ---------------------------------------------------------------------------
BASE_CMDS=(gcc g++ make git python3 rsync wget curl tar xz patch perl bc bison flex gawk)
MISSING=()
for c in "${BASE_CMDS[@]}"; do
	command -v "$c" >/dev/null 2>&1 || MISSING+=("$c")
done
if [ "${#MISSING[@]}" -gt 0 ]; then
	warn "缺少基础命令：${MISSING[*]}"
	echo "Ubuntu/Debian 可执行："
	echo "  sudo apt-get update && sudo apt-get install -y \\"
	echo "    bc bison build-essential bzip2 ca-certificates ccache clang cmake cpio curl \\"
	echo "    device-tree-compiler dos2unix file flex g++-multilib gawk gcc-multilib \\"
	echo "    gettext git gperf jq libbpf-dev libclang-dev libdw-dev libelf-dev libfuse-dev \\"
	echo "    libncurses-dev libssl-dev libtool-bin libzstd-dev lld llvm ninja-build patch \\"
	echo "    perl pkgconf python3 python3-cryptography python3-dev python3-packaging \\"
	echo "    python3-pyelftools python3-setuptools qemu-utils rsync swig texinfo unzip \\"
	echo "    wget xsltproc xz-utils zlib1g-dev zstd"
	die "请先补齐依赖"
fi

# WSL 继承的 Windows PATH 会被 OpenWrt rules.mk 按空格重拆，必须先清洗
clean_path

# ---------------------------------------------------------------------------
# 磁盘空间检查（完整编译建议 ≥ 20GB 可用）
# ---------------------------------------------------------------------------
AVAIL_KB=$(df -Pk "$AX9000_ROOT" | awk 'NR==2 {print $4}')
if [ -n "$AVAIL_KB" ] && [ "$AVAIL_KB" -lt 20971520 ]; then
	warn "可用磁盘不足 20GB（当前约 $((AVAIL_KB / 1024 / 1024))GB），完整编译可能失败"
fi

log "基础检查通过"