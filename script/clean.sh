#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# AX9000 Full-NSS 清理入口：删除完整编译 / 极速重打包产生的全部生成物。
# 仓库输入（Config/、Files/、Patches/、script/、.github/、README.md、.env 等）不会被删除。
# 全部逻辑在 script/steps/11_clean.sh 中；本脚本只负责参数映射。
#
# 用法:
#   ./script/clean.sh                 # 删除全部生成物（源码树、缓存、产物与日志）
#   ./script/clean.sh --keep-source   # 保留 wrt/ 源码树与 dl/，只清构建输出
#   ./script/clean.sh --keep-cache    # 保留 .cache/（mihomo / SmartDNS / Gately 下载缓存）
#   ./script/clean.sh --dry-run       # 只预览将删除的内容，不实际删除
#   ./script/clean.sh --help

set -euo pipefail

STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/steps" && pwd)"
# shellcheck source=common.sh
source "$STEP_DIR/../common.sh"
load_env_file

usage() {
	sed -n '/^# 用法:/,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' | sed '$d'
}

while [ $# -gt 0 ]; do
	case "$1" in
		--dry-run|-n)   export DRY_RUN=1; shift ;;
		--keep-source)  export KEEP_SOURCE=1; shift ;;
		--keep-cache)   export KEEP_CACHE=1; shift ;;
		-h|--help)      usage; exit 0 ;;
		*) echo "未知参数：$1（用 --help 查看用法）" >&2; exit 1 ;;
	esac
done

bash "$STEP_DIR/11_clean.sh"