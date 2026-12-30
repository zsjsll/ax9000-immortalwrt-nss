#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 07：make defconfig + 配置审计 —— 吸收旧 Scripts/Verify.sh 的全部逻辑
# 与 Build-Local.sh 的"SmartDNS 未启用时用占位文件跳过审计"处理。
# 环境变量：WRT_DIR JOBS；NEED_SMARTDNS（来自状态文件，05_download 写入）；
#           DEFCONFIG_ONLY=1 只生成配置不审计（快速预检）。
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

NEED_SMARTDNS="$(state_get NEED_SMARTDNS || true)"
[ -n "$NEED_SMARTDNS" ] || NEED_SMARTDNS=0

log "生成最终配置：make defconfig（feeds 中 qt5/fwknopd 的 recursive dependency 告警属上游已知问题，不影响 .config 写出）"
( cd "$WRT_DIR" && make defconfig -j"$JOBS" )

if [ "${DEFCONFIG_ONLY:-0}" -eq 1 ]; then
	log "仅生成配置模式（DEFCONFIG_ONLY），跳过审计"
	exit 0
fi

# ---------------------------------------------------------------------------
# 配置审计（原 Verify.sh 逻辑内联）
# ---------------------------------------------------------------------------
CONFIG_FILE="$WRT_DIR/.config"
echo "=== Auditing resolved .config for AX9000 (SMEM U-Boot layout) & Full NSS ==="

REQUIRED_SYMBOLS=(
	"CONFIG_TARGET_qualcommax=y"
	"CONFIG_TARGET_qualcommax_ipq807x=y"
	"CONFIG_TARGET_qualcommax_ipq807x_DEVICE_xiaomi_ax9000-stock=y"
	"CONFIG_ATH11K_NSS_SUPPORT=y"
	"CONFIG_PACKAGE_nss-firmware=y"
	"CONFIG_PACKAGE_nss-eip-firmware=y"
	"CONFIG_PACKAGE_kmod-qca-nss-dp=y"
	"CONFIG_PACKAGE_kmod-qca-ssdk=y"
	"CONFIG_PACKAGE_kmod-qca-nss-drv=y"
	"CONFIG_PACKAGE_kmod-qca-nss-ecm=y"
	"CONFIG_PACKAGE_kmod-qca-nss-crypto=y"
	"CONFIG_PACKAGE_kmod-qca-nss-drv-wifi-meshmgr=y"
	"CONFIG_PACKAGE_kmod-qca-nss-drv-pppoe=y"
	"CONFIG_PACKAGE_kmod-qca-nss-drv-bridge-mgr=y"
	"CONFIG_PACKAGE_kmod-qca-nss-drv-vlan-mgr=y"
	"CONFIG_PACKAGE_kmod-qca-nss-drv-lag-mgr=y"
	"CONFIG_PACKAGE_kmod-qca-nss-drv-qdisc=y"
	"CONFIG_PACKAGE_kmod-qca-nss-drv-igs=y"
	"CONFIG_PACKAGE_kmod-qca-mcs=y"
	"CONFIG_PACKAGE_sqm-scripts-nss=y"
	"CONFIG_PACKAGE_kmod-hwmon-emc2305=y"
	"CONFIG_PACKAGE_luci-app-openclash=y"
)

VERIFY_PLACEHOLDERS=()
cleanup_verify_placeholders() {
	local f
	for f in "${VERIFY_PLACEHOLDERS[@]:-}"; do
		[ -n "$f" ] && rm -f "$f"
	done
	# set -e 下 trap 返回非零会覆盖脚本正常退出码，必须显式返回 0
	return 0
}
trap cleanup_verify_placeholders EXIT

# 预置文件硬性检查：SmartDNS 未启用时用临时占位跳过（审计后删除）
if [ "$NEED_SMARTDNS" -eq 0 ]; then
	log "SmartDNS 未启用：临时补齐审计所需的 SmartDNS 预置文件占位（审计后自动删除）"
	ph_so="$WRT_DIR/files/usr/lib/smartdns/smartdns_ui.so"
	ph_idx="$WRT_DIR/files/usr/share/smartdns/wwwroot/index.html"
	if [ ! -e "$ph_so" ]; then
		mkdir -p "$(dirname "$ph_so")"
		printf '#!/bin/sh\nexit 0\n' > "$ph_so"
		chmod +x "$ph_so"
		VERIFY_PLACEHOLDERS+=("$ph_so")
	fi
	if [ ! -e "$ph_idx" ]; then
		mkdir -p "$(dirname "$ph_idx")"
		: > "$ph_idx"
		VERIFY_PLACEHOLDERS+=("$ph_idx")
	fi
fi

if [ ! -x "$WRT_DIR/files/etc/openclash/core/clash_meta" ]; then
	echo "❌ MISSING PREBUILT FILE: files/etc/openclash/core/clash_meta" >&2
	exit 1
fi
if [ ! -x "$WRT_DIR/files/usr/lib/smartdns/smartdns_ui.so" ] || [ ! -f "$WRT_DIR/files/usr/share/smartdns/wwwroot/index.html" ]; then
	echo "❌ MISSING PREBUILT FILE: files/usr/lib/smartdns/smartdns_ui.so or wwwroot" >&2
	exit 1
fi

MISSING=0
for SYM in "${REQUIRED_SYMBOLS[@]}"; do
	if ! grep -Fxq "$SYM" "$CONFIG_FILE"; then
		echo "❌ MISSING REQUIRED SYMBOL: $SYM" >&2
		MISSING=1
	else
		echo "  ✓ $SYM"
	fi
done

if grep -Fxq "CONFIG_TARGET_qualcommax_ipq807x_DEVICE_xiaomi_ax9000=y" "$CONFIG_FILE"; then
	echo "❌ ERROR: OpenWrt expand layout (xiaomi_ax9000) must NOT be enabled alongside custom U-Boot SMEM layout!" >&2
	MISSING=1
fi

if [ "$MISSING" -ne 0 ]; then
	echo "Configuration audit FAILED!" >&2
	exit 1
fi

echo "Configuration audit PASSED!"
log "配置审计通过"