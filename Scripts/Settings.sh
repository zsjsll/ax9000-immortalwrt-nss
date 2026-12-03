#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

cd "$GITHUB_WORKSPACE/wrt"

# 1. 移除官方在线升级插件（自定义满血 NSS 内核不可混刷官方原版源）
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "/attendedsysupgrade/d" {} +

# 2. 保持 LuCI 官方默认主题 Bootstrap（不再强制替换为 Argon）
#    原因：luci -> luci-light 是硬依赖，若这里把 luci-theme-bootstrap 换成 luci-theme-argon，
#    seed 中 "# CONFIG_PACKAGE_luci-theme-argon is not set" 必然被依赖覆盖而失效。
#    如需 Argon，请在 Config/AX9000-NSS.txt 中显式写 CONFIG_PACKAGE_luci-theme-argon=y。

# 3. 修改默认 LAN IP、子网掩码与主机名（默认对齐你现有的 YueRouter: 10.31.0.1 / 255.255.0.0）
CFG_FILE="./package/base-files/files/bin/config_generate"
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" "$CFG_FILE"
sed -i "s/255\.255\.255\.0/$WRT_NETMASK/g" "$CFG_FILE"
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" "$CFG_FILE"

find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js" -exec sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" {} +

# 4. 在 LuCI 状态页附加满血 NSS 编译版本与时间标识
find ./feeds/luci/modules/luci-mod-status/ -type f -name "10_system.js" -exec sed -i "s/(\(luciversion || ''\))/(\1) + (' \/ Full-NSS-$WRT_DATE')/g" {} +

# 5. 设置默认无线国家码为 CN（不硬编码明文 Wi-Fi 密码到公开/云端仓库，首启保持安全状态或继承恢复配置）
WIFI_UC="./package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
if [ -f "$WIFI_UC" ]; then
	sed -i "s/country='.*'/country='CN'/g" "$WIFI_UC" || true
fi

# 6. 注入预置根目录覆盖文件（含解锁 160MHz BDF、LED 驱动服务、最新 Mihomo 内核及 SmartDNS UI 插件）
mkdir -p ./files/etc/openclash/core ./files/usr/lib/smartdns ./files/usr/share/smartdns
if [ -d "$GITHUB_WORKSPACE/Files" ]; then
	cp -rf "$GITHUB_WORKSPACE/Files/." ./files/
	chmod +x ./files/usr/sbin/* ./files/etc/init.d/* ./files/etc/uci-defaults/* 2>/dev/null || true
fi

echo "Pre-downloading OpenClash arm64 Meta (mihomo) core..."
curl -fSL --connect-timeout 30 --retry 3 \
	"https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-arm64.tar.gz" \
	-o /tmp/clash_meta.tar.gz
tar -xzf /tmp/clash_meta.tar.gz -C /tmp clash
install -m 0755 /tmp/clash ./files/etc/openclash/core/clash_meta
rm -f /tmp/clash_meta.tar.gz /tmp/clash

echo "Pre-downloading SmartDNS Web UI plugin (smartdns_ui.so + wwwroot)..."
SDNS_URL=$(curl -sL "https://api.github.com/repos/pymumu/smartdns/releases/latest" | \
	jq -r '.assets[] | select(.name | test("aarch64-linux-all\\.tar\\.gz$")) | .browser_download_url' | head -n 1)
curl -fSL --connect-timeout 30 --retry 3 "$SDNS_URL" -o /tmp/sdns-all.tar.gz
mkdir -p /tmp/sdns-extract
tar -xzf /tmp/sdns-all.tar.gz -C /tmp/sdns-extract
install -m 0755 /tmp/sdns-extract/smartdns/usr/local/lib/smartdns/smartdns_ui.so ./files/usr/lib/smartdns/smartdns_ui.so
cp -rf /tmp/sdns-extract/smartdns/usr/share/smartdns/wwwroot ./files/usr/share/smartdns/wwwroot
rm -rf /tmp/sdns-all.tar.gz /tmp/sdns-extract

# 7. 写入核心编译配置
cat "$GITHUB_WORKSPACE/Config/AX9000-NSS.txt" >> ./.config

# 7. 追加 GitHub Actions 页面临时传入的附加包配置（如有）
if [ -n "${WRT_EXTRA_PACKAGES:-}" ]; then
	echo "" >> ./.config
	echo "# Extra packages from workflow_dispatch" >> ./.config
	printf '%b\n' "$WRT_EXTRA_PACKAGES" >> ./.config
fi
