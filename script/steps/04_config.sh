#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 04：生成并定制 .config —— 吸收旧 Scripts/Settings.sh 与
# Build-Local.sh 的本地增强版（git 基线恢复、防重复叠加，以本地版为准）。
# 环境变量：WRT_DIR WRT_IP WRT_NETMASK WRT_NAME WRT_EXTRA_PACKAGES
#           KEEP_CONFIG=1 保留已有 .config 仅追加 seed；WRT_DATE（无则自动生成）
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

# WRT_DATE 优先取状态文件（同一次链路统一时间戳）
WRT_DATE="$(state_get WRT_DATE || true)"
[ -n "$WRT_DATE" ] || state_set WRT_DATE "$(TZ=Asia/Shanghai date +'%Y.%m.%d-%H%M')"
WRT_DATE="$(state_get WRT_DATE)"

# ---------------------------------------------------------------------------
# 1. 写入 .config（默认覆盖；KEEP_CONFIG=1 时保留已有仅追加）
# ---------------------------------------------------------------------------
log "写入编译配置：$CONFIG_SEED"
if [ "${KEEP_CONFIG:-0}" -eq 1 ] && [ -f "$WRT_DIR/.config" ]; then
	cat "$CONFIG_SEED" >> "$WRT_DIR/.config"
else
	cp -f "$CONFIG_SEED" "$WRT_DIR/.config"
fi

# ---------------------------------------------------------------------------
# 2. 移除官方在线升级插件（自定义 NSS 内核不可混刷官方原版源）
# ---------------------------------------------------------------------------
log "移除官方在线升级插件"
find "$WRT_DIR/feeds/luci/collections/" -type f -name "Makefile" -exec sed -i "/attendedsysupgrade/d" {} + 2>/dev/null || true

# ---------------------------------------------------------------------------
# 3. 默认 LAN IP / 子网掩码 / 主机名
#    先恢复到 git 基线，保证重复执行时 sed 仍能匹配官方默认值
# ---------------------------------------------------------------------------
log "设置默认 LAN IP / 掩码 / 主机名：$WRT_IP / $WRT_NETMASK / $WRT_NAME"
CFG_GEN="$WRT_DIR/package/base-files/files/bin/config_generate"

git -C "$WRT_DIR" checkout -- package/base-files/files/bin/config_generate 2>/dev/null || true
while IFS= read -r js; do
	rel="${js#"$WRT_DIR/feeds/luci/"}"
	git -C "$WRT_DIR/feeds/luci" checkout -- "$rel" 2>/dev/null || true
done < <(find "$WRT_DIR/feeds/luci/modules/luci-mod-system/" -type f -name "flash.js" 2>/dev/null)

if [ -f "$CFG_GEN" ]; then
	sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" "$CFG_GEN"
	sed -i "s/255\.255\.255\.0/$WRT_NETMASK/g" "$CFG_GEN"
	sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" "$CFG_GEN"
fi
find "$WRT_DIR/feeds/luci/modules/luci-mod-system/" -type f -name "flash.js" \
	-exec sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" {} + 2>/dev/null || true

# ---------------------------------------------------------------------------
# 4. LuCI 状态页附加满血 NSS 编译版本标识（重复执行不会叠加）
# ---------------------------------------------------------------------------
log "在 LuCI 状态页追加编译标识（Full-NSS-$WRT_DATE）"
while IFS= read -r js; do
	grep -q 'Full-NSS-' "$js" || sed -i "s/(\(luciversion || ''\))/(\1) + (' \/ Full-NSS-$WRT_DATE')/g" "$js"
done < <(find "$WRT_DIR/feeds/luci/modules/luci-mod-status/" -type f -name "10_system.js" 2>/dev/null)

# ---------------------------------------------------------------------------
# 5. 默认无线国家码 CN（不硬编码明文 Wi-Fi 密码，首启保持安全状态）
# ---------------------------------------------------------------------------
WIFI_UC="$WRT_DIR/package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
if [ -f "$WIFI_UC" ]; then
	sed -i "s/country='.*'/country='CN'/g" "$WIFI_UC" || true
fi

# ---------------------------------------------------------------------------
# 6. 重建 wrt/files（清空后仅由 Files/ 填充，避免上一轮残留）
#    当前含：解锁 160MHz 的 QCN9074 board-2.bin、AX9000 NSS 兼容性 uci-defaults
# ---------------------------------------------------------------------------
log "重建 wrt/files（清空后仅由 Files/ 填充）"
rm -rf "$WRT_DIR/files"
mkdir -p "$WRT_DIR/files/etc/openclash/core" "$WRT_DIR/files/usr/lib/smartdns" "$WRT_DIR/files/usr/share/smartdns"
if [ -d "$AX9000_ROOT/Files" ]; then
	cp -rf "$AX9000_ROOT/Files/." "$WRT_DIR/files/"
	chmod +x "$WRT_DIR"/files/usr/sbin/* "$WRT_DIR"/files/etc/init.d/* "$WRT_DIR"/files/etc/uci-defaults/* 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# 7. 追加临时传入的附加包配置（CI workflow_dispatch 的 EXTRA_PACKAGES，多行用 \n）
# ---------------------------------------------------------------------------
if [ -n "$WRT_EXTRA_PACKAGES" ]; then
	{
		echo ""
		echo "# Extra packages from workflow_dispatch"
		printf '%b\n' "$WRT_EXTRA_PACKAGES"
	} >> "$WRT_DIR/.config"
fi

log ".config 定制完成"