#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 11：清理编译生成物，释放磁盘空间。
# 仓库输入（Config/、Files/、Patches/、script/、.github/、README.md、.env 等）不会被删除。
# 环境变量：DRY_RUN=1 只预览；KEEP_SOURCE=1 保留 wrt/ 源码树与 dl/；KEEP_CACHE=1 保留 .cache/
# 默认删除：wrt/、ax9000_firmware/、upload/、logs/、.cache/、.wrt-clone.*，
#   以及遗留旧目录 dist/、build-logs/、build-reports/
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

human_kb() {
	awk -v kb="$1" 'BEGIN {
		if (kb >= 1048576) printf "%.2f GiB", kb / 1048576;
		else if (kb >= 1024) printf "%.2f MiB", kb / 1024;
		else printf "%d KiB", kb;
	}'
}

TARGETS=()
add_target() { TARGETS+=("$1"); }

if [ "${KEEP_SOURCE:-0}" -eq 1 ]; then
	if [ -d "$WRT_DIR" ]; then
		for rel in bin build_dir staging_dir tmp .ccache feeds files logs; do
			add_target "$WRT_DIR/$rel"
		done
		add_target "$WRT_DIR/.config"
		add_target "$WRT_DIR/.config.old"
		add_target "$WRT_DIR/package/feeds"
	else
		warn "未找到 wrt/ 源码树，跳过 wrt 内部清理"
	fi
else
	add_target "$WRT_DIR"
fi

add_target "$AX9000_ROOT/$AX9000_OUT_NAME"
add_target "$AX9000_ROOT/upload"
add_target "$LOG_DIR"

if [ "${KEEP_CACHE:-0}" -eq 0 ]; then
	add_target "$CACHE_DIR"
else
	log "已设 KEEP_CACHE=1：保留 .cache/"
fi

# 遗留旧目录（脚本改造前的产物/日志位置）
add_target "$AX9000_ROOT/dist"
add_target "$AX9000_ROOT/build-logs"
add_target "$AX9000_ROOT/build-reports"

# 临时 clone 目录
shopt -s nullglob
for d in "$AX9000_ROOT"/.wrt-clone.*; do
	add_target "$d"
done
shopt -u nullglob

EXISTING=()
for t in "${TARGETS[@]}"; do
	[ -e "$t" ] || continue
	# 安全校验：只允许删除仓库根目录下的路径
	case "$t" in
		"$AX9000_ROOT"/*) EXISTING+=("$t") ;;
		*)                warn "跳过仓库之外的路径：$t" ;;
	esac
done

if [ "${#EXISTING[@]}" -eq 0 ]; then
	log "没有需要清理的编译生成物。"
	exit 0
fi

log "将删除以下路径："
TOTAL_KB=0
for t in "${EXISTING[@]}"; do
	size_kb=$(du -sk -- "$t" 2>/dev/null | awk '{print $1}' || echo 0)
	TOTAL_KB=$((TOTAL_KB + size_kb))
	printf '  %-12s %s\n' "$(human_kb "$size_kb")" "${t#"$AX9000_ROOT"/}"
done
printf '合计约：%s\n' "$(human_kb "$TOTAL_KB")"

if [ "${DRY_RUN:-0}" -eq 1 ]; then
	log "（DRY_RUN=1）仅预览，未删除任何文件。"
	exit 0
fi

for t in "${EXISTING[@]}"; do
	rm -rf -- "$t"
	log "已删除：${t#"$AX9000_ROOT"/}"
done

log "清理完成（释放约 $(human_kb "$TOTAL_KB")）。"
if [ "${KEEP_SOURCE:-0}" -eq 1 ]; then
	log "已保留 wrt/ 源码树与 wrt/dl/，下次运行 script/build.sh 会重新安装 feeds 并编译。"
else
	log "下次运行 script/build.sh 会自动重新拉取源码并编译；也可运行 script/build.sh --fast 从 Releases 快速打包。"
fi