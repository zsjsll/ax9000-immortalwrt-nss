#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 09：收集固件产物到产物目录。
#   - 本地：OUT_DIR 未设置时由 resolve_out_dir 决定
#     （WSL 有桌面 → <桌面>/ax9000_firmware；否则 <root>/ax9000_firmware）
#   - CI：YAML 中设置 OUT_DIR=$GITHUB_WORKSPACE/upload，并额外打包 vermagic
#     匹配的内核模块包（CI_COLLECT_PKGS=1 时启用）
# 环境变量：WRT_DIR OUT_DIR CACHE_DIR；COLLECT_MODE=overwrite|merge
#   overwrite（默认，完整编译）：清空目标目录后收集；merge（重打包）：追加收集。
# 写出状态：WRT_KVER WRT_LUCI_LIST
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

OUT_DIR="$(resolve_out_dir)"
COLLECT_MODE="${COLLECT_MODE:-overwrite}"

OUT_SRC="$WRT_DIR/bin/targets/qualcommax/ipq807x"
log "编译原始产物目录：$OUT_SRC"
[ -d "$OUT_SRC" ] || die "未找到产物目录：$OUT_SRC（编译可能失败）"

# 安全校验：拒绝清空危险路径
case "$OUT_DIR" in
	""|"/"|"$AX9000_ROOT"|"$HOME")
		die "OUT_DIR 指向不安全路径，拒绝清空：$OUT_DIR"
		;;
esac

if [ "$COLLECT_MODE" = "overwrite" ]; then
	log "清空旧产物目录：$OUT_DIR"
	rm -rf "$OUT_DIR"
fi
mkdir -p "$OUT_DIR"

COPIED=0
LINKED=0
while IFS= read -r f; do
	# 优先硬链接：不占额外空间，且 wrt/bin 中仍保留产物（增量重编不会重新打包镜像）
	if ln -f "$f" "$OUT_DIR/" 2>/dev/null; then
		LINKED=$((LINKED + 1))
	else
		warn "硬链接失败（可能跨文件系统），改用复制：$f"
		cp -f "$f" "$OUT_DIR/" && COPIED=$((COPIED + 1))
	fi
done < <(find "$OUT_SRC" -maxdepth 1 -type f \
	\( -name '*ax9000*' -o -name '*imagebuilder*' -o -name 'sha256sums' -o -name '*.manifest' \) 2>/dev/null)

if [ $((LINKED + COPIED)) -gt 0 ]; then
	log "已将 $LINKED 个产物链接到：$OUT_DIR（其中 $COPIED 个因跨文件系统改为复制）"
	find "$OUT_DIR" -mindepth 1 -maxdepth 1 -type f -printf '%f\t%k KB\n' | sort
else
	warn "未在 $OUT_SRC 找到固件产物，请检查上方编译日志"
fi

# CI 专属：打包同批次 vermagic 完全匹配的内核模块与软件包仓库（方便日后离线补装）
if [ "${CI_COLLECT_PKGS:-0}" -eq 1 ]; then
	WRT_DATE="$(state_get WRT_DATE || true)"
	[ -n "$WRT_DATE" ] || WRT_DATE="$(TZ=Asia/Shanghai date +'%Y.%m.%d-%H%M')"
	tar -I 'zstd -T0 -3' -cf "$OUT_DIR/ax9000-matching-packages-${WRT_DATE}.tar.zst" \
		-C "$WRT_DIR/bin" packages targets/qualcommax/ipq807x/packages
	log "已打包 vermagic 匹配内核模块包"
fi

# 从 manifest 提取内核版本与 LuCI 插件清单（CI 发版文案 / 本地信息使用）
KVER=$(find "$WRT_DIR/bin/targets/" -type f -name "*.manifest" -exec grep -oP '^kernel - \K[0-9]+\.[0-9]+\.[0-9]+' {} \; 2>/dev/null | head -n 1 || echo "unknown")
LUCI_LIST=$(find "$WRT_DIR/bin/targets/" -type f -name "*.manifest" -exec grep -oP '^luci-(app|theme)[^ ]*' {} \; 2>/dev/null | sort -u | tr '\n' ' ' || true)
state_set WRT_KVER "$KVER"
state_set WRT_LUCI_LIST "$LUCI_LIST"

log "产物收集完成：$OUT_DIR"