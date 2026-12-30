#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 05：按 Config/AX9000-NSS.txt 的真实开关预下载第三方内核/前端
#   - mihomo (OpenClash Meta) 内核 → wrt/files/etc/openclash/core/clash_meta
#   - SmartDNS UI（smartdns_ui.so + wwwroot）→ wrt/files/usr/lib|share/smartdns/
# 带 .cache 缓存；下载失败仅警告不中止（与本地版行为一致）。
# 环境变量：WRT_DIR CACHE_DIR GITHUB_TOKEN；SKIP_DOWNLOAD=1 跳过。
# 写出状态：NEED_SMARTDNS（供 07_defconfig 的审计占位逻辑使用）
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
# shellcheck source=../downloads.sh
source "$_STEP_DIR/../downloads.sh"
step_init

if [ "${SKIP_DOWNLOAD:-0}" -eq 1 ]; then
	log "已指定 SKIP_DOWNLOAD，跳过预下载"
	exit 0
fi

# ---------------------------------------------------------------------------
# 按配置开关决定下载项
# ---------------------------------------------------------------------------
if cfg_is CONFIG_PACKAGE_luci-app-openclash; then
	if cfg_is CONFIG_LUCI_APP_OPENCLASH_INCLUDE_CORE; then
		log "OpenClash 已启用且 INCLUDE_CORE=y：内核随包打包，跳过 mihomo 预下载"
	else
		download_mihomo_to "$WRT_DIR/files/etc/openclash/core/clash_meta"
	fi
else
	log "OpenClash 未启用，跳过 mihomo 下载"
fi

NEED_SMARTDNS=0
if cfg_is CONFIG_PACKAGE_luci-app-smartdns || cfg_is CONFIG_PACKAGE_smartdns; then
	NEED_SMARTDNS=1
	download_smartdns_ui_to \
		"$WRT_DIR/files/usr/lib/smartdns/smartdns_ui.so" \
		"$WRT_DIR/files/usr/share/smartdns/wwwroot"
else
	log "SmartDNS 未启用，跳过 SmartDNS UI 下载"
fi

# 供 07_defconfig 审计使用（SmartDNS 未启用时需用占位文件跳过硬性检查）
printf 'NEED_SMARTDNS=%s\n' "$NEED_SMARTDNS" >> "$AX9000_STATE_FILE"
export NEED_SMARTDNS

log "预下载完成"