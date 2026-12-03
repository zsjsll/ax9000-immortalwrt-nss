#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

cd "$GITHUB_WORKSPACE/wrt"

# 1. 移除官方在线升级插件（自定义满血 NSS 内核不可混刷官方原版源）
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "/attendedsysupgrade/d" {} +

# 2. 保持 LuCI 官方默认主题 Bootstrap（下面这条 Argon 替换已停用）
#    如需改用 Argon，取消下一行注释，并在 Config/AX9000-NSS.txt 中打开
#    luci-theme-argon / luci-app-argon-config / luci-i18n-argon-config-zh-cn
# find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "s/luci-theme-bootstrap/luci-theme-argon/g" {} +

# 3. 修改默认 LAN IP、子网掩码与主机名（由工作流注入 WRT_IP / WRT_NETMASK / WRT_NAME，
#    默认 192.168.31.1 / 255.255.255.0 / ABC；本地手动运行需先 export 这三个变量）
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

# 6. 注入 Files/ 预置覆盖文件（当前包含：解锁 160MHz 的 QCN9074 board-2.bin、
#    AX9000 NSS 兼容性 uci-defaults 脚本；LED 灯效脚本已移除，不再包含 LED 服务）
mkdir -p ./files/etc/openclash/core ./files/usr/lib/smartdns ./files/usr/share/smartdns
if [ -d "$GITHUB_WORKSPACE/Files" ]; then
	cp -rf "$GITHUB_WORKSPACE/Files/." ./files/
	chmod +x ./files/usr/sbin/* ./files/etc/init.d/* ./files/etc/uci-defaults/* 2>/dev/null || true
fi

# 以下为 CI 构建期的无条件预下载（Verify.sh 会校验这两个预置文件是否到位；
# 本地编译由 Build-Local.sh 按 Config/AX9000-NSS.txt 的开关决定是否下载）
echo "Pre-downloading OpenClash arm64 Meta (mihomo) core..."
curl -fSL --connect-timeout 30 --retry 3 \
	"https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-arm64.tar.gz" \
	-o /tmp/clash_meta.tar.gz
tar -xzf /tmp/clash_meta.tar.gz -C /tmp clash
install -m 0755 /tmp/clash ./files/etc/openclash/core/clash_meta
rm -f /tmp/clash_meta.tar.gz /tmp/clash

echo "Pre-downloading SmartDNS Web UI plugin (smartdns_ui.so + wwwroot)..."
# 获取顺序：1) 原来的匿名 API\n#            2) 有 GITHUB_TOKEN 时用认证 API（5000 次/小时）
#            3) 不访问 API：releases/latest 重定向 + 网页资产列表
# 三种方式全部失败则直接中止构建（缺 smartdns_ui.so 会让 Verify.sh 审计失败）
resolve_smartdns_asset_url() {
	local url
	url=$(curl -fsSL --connect-timeout 15 \
		"https://api.github.com/repos/pymumu/smartdns/releases/latest" 2>/dev/null \
		| jq -r '.assets[]? | select(.name | test("aarch64-linux-all\\.tar\\.gz$")) | .browser_download_url' 2>/dev/null \
		| head -n 1)
	if [ -n "$url" ] && [ "$url" != "null" ]; then
		printf '%s\n' "$url"
		return 0
	fi

	if [ -n "${GITHUB_TOKEN:-}" ]; then
		url=$(curl -fsSL --connect-timeout 15 \
			-H "Authorization: Bearer $GITHUB_TOKEN" \
			-H "Accept: application/vnd.github+json" \
			"https://api.github.com/repos/pymumu/smartdns/releases/latest" 2>/dev/null \
			| jq -r '.assets[]? | select(.name | test("aarch64-linux-all\\.tar\\.gz$")) | .browser_download_url' 2>/dev/null \
			| head -n 1)
		if [ -n "$url" ] && [ "$url" != "null" ]; then
			printf '%s\n' "$url"
			return 0
		fi
	fi

	local tag asset
	tag=$(curl -fsSL -o /dev/null -w '%{url_effective}' \
		"https://github.com/pymumu/smartdns/releases/latest" 2>/dev/null \
		| sed -n 's#.*/tag/##p')
	[ -n "$tag" ] || return 1

	asset=$(curl -fsSL "https://github.com/pymumu/smartdns/releases/expanded_assets/${tag}" 2>/dev/null \
		| grep -oE "/pymumu/smartdns/releases/download/[^\"']*aarch64-linux-all\\.tar\\.gz" \
		| head -n 1)
	[ -n "$asset" ] || return 1

	printf 'https://github.com%s\n' "$asset"
}

SDNS_URL=""
SDNS_URL=$(resolve_smartdns_asset_url) || {
	echo "ERROR: 无法获取 SmartDNS 发布包地址（匿名 API 被限流，认证 API 与网页解析也未拿到），构建中止" >&2
	exit 1
}
echo "SmartDNS 下载地址：$SDNS_URL"
curl -fSL --connect-timeout 30 --retry 3 "$SDNS_URL" -o /tmp/sdns-all.tar.gz || {
	echo "ERROR: SmartDNS 安装包下载失败，构建中止" >&2
	exit 1
}
mkdir -p /tmp/sdns-extract
tar -xzf /tmp/sdns-all.tar.gz -C /tmp/sdns-extract || {
	echo "ERROR: SmartDNS 安装包解压失败，构建中止" >&2
	exit 1
}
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
