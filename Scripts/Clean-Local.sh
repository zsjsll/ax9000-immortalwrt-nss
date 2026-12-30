#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# AX9000 Full-NSS 本地编译产物清理脚本
# 删除本地完整编译 / 极速重打包产生的全部文件，释放磁盘空间。
# 仓库输入（Config/、Files/、Patches/、Scripts/、.github/、README.md、.env 等）不会被删除。
#
# 用法:
#   ./Scripts/Clean-Local.sh                # 删除全部生成物（含 wrt/ 源码树、缓存、产物与日志）
#   ./Scripts/Clean-Local.sh --keep-source  # 保留 wrt/ 源码树与 wrt/dl/，只清构建输出
#   ./Scripts/Clean-Local.sh --keep-cache   # 保留 .cache/（mihomo / SmartDNS / Gately 下载缓存）
#   ./Scripts/Clean-Local.sh --dry-run      # 只预览将删除的内容，不实际删除
#   ./Scripts/Clean-Local.sh --yes          # 兼容旧用法（默认即直接删除，无需确认）
#   ./Scripts/Clean-Local.sh --help
#
# 说明:
#   默认删除：wrt/、dist/、upload/、build-logs/、build-reports/、.cache/、.wrt-clone.*
#   --keep-source 只删 wrt/ 内的 bin/、build_dir/、staging_dir/、tmp/、.ccache/、feeds/、
#   files/、logs/、.config*、package/feeds/，保留源码树与 dl/

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
[ -n "$ROOT_DIR" ] && [ "$ROOT_DIR" != "/" ] || { echo "错误：无法确定仓库根目录" >&2; exit 1; }
WRT_DIR="$ROOT_DIR/wrt"

DRY_RUN=0
KEEP_SOURCE=0
KEEP_CACHE=0

log()  { printf '\033[1;32m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { printf '\033[1;33m[警告]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[错误]\033[0m %s\n' "$*" >&2; exit 1; }
usage() {
	sed -n '/^# 用法:/,/^# 说明:/p' "${BASH_SOURCE[0]}" \
		| sed 's/^# \{0,1\}//' | sed '$d'
}
human_kb() {
	awk -v kb="$1" 'BEGIN {
		if (kb >= 1048576) printf "%.2f GiB", kb / 1048576;
		else if (kb >= 1024) printf "%.2f MiB", kb / 1024;
		else printf "%d KiB", kb;
	}'
}

for arg in "$@"; do
	case "$arg" in
		--dry-run|-n)   DRY_RUN=1 ;;
		--yes|-y)       : ;; # 兼容旧用法；默认即直接删除
		--keep-source)  KEEP_SOURCE=1 ;;
		--keep-cache)   KEEP_CACHE=1 ;;
		-h|--help)      usage; exit 0 ;;
		*)              die "未知参数：$arg（用 --help 查看用法）" ;;
	esac
done

TARGETS=()
add_target() { TARGETS+=("$1"); }

if [ "$KEEP_SOURCE" -eq 1 ]; then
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

add_target "$ROOT_DIR/dist"
add_target "$ROOT_DIR/upload"
add_target "$ROOT_DIR/build-logs"
add_target "$ROOT_DIR/build-reports"

if [ "$KEEP_CACHE" -eq 0 ]; then
	add_target "$ROOT_DIR/.cache"
else
	log "已指定 --keep-cache：保留 .cache/"
fi

# Build-Local 可能遗留的临时 clone 目录
shopt -s nullglob
for d in "$ROOT_DIR"/.wrt-clone.*; do
	add_target "$d"
done
shopt -u nullglob

EXISTING=()
for t in "${TARGETS[@]}"; do
	[ -e "$t" ] || continue
	# 安全校验：只允许删除仓库根目录下的路径
	case "$t" in
		"$ROOT_DIR"/*) EXISTING+=("$t") ;;
		*)             warn "跳过仓库之外的路径：$t" ;;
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
	printf '  %-12s %s\n' "$(human_kb "$size_kb")" "${t#"$ROOT_DIR"/}"
done
printf '合计约：%s\n' "$(human_kb "$TOTAL_KB")"

if [ "$DRY_RUN" -eq 1 ]; then
	log "（--dry-run）仅预览，未删除任何文件。"
	exit 0
fi

for t in "${EXISTING[@]}"; do
	rm -rf -- "$t"
	log "已删除：${t#"$ROOT_DIR"/}"
done

log "清理完成（释放约 $(human_kb "$TOTAL_KB")）。"
if [ "$KEEP_SOURCE" -eq 1 ]; then
	log "已保留 wrt/ 源码树与 wrt/dl/，下次运行 ./Scripts/Build-Local.sh 会重新安装 feeds 并编译。"
else
	log "下次运行 ./Scripts/Build-Local.sh 会自动重新拉取源码并编译；也可先 ./Scripts/Repack-Local.sh --download 从 Releases 快速打包。"
fi
