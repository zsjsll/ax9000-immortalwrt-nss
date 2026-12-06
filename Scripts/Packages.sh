#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

cd "$GITHUB_WORKSPACE/wrt"

UPDATE_PACKAGE() {
	local PKG_NAME=$1
	local PKG_REPO=$2
	local PKG_BRANCH=$3
	local PKG_SPECIAL=${4:-}
	local PKG_LIST=("$PKG_NAME")
	if [ -n "${5:-}" ]; then
		local EXTRA_LIST=()
		read -r -a EXTRA_LIST <<< "${5:-}"
		PKG_LIST+=("${EXTRA_LIST[@]}")
	fi
	local REPO_NAME=${PKG_REPO#*/}
	local REPO_PATH="./package/$REPO_NAME"

	echo "=== Updating package: $PKG_NAME ($PKG_REPO@$PKG_BRANCH) ==="
	for NAME in "${PKG_LIST[@]}"; do
		local FOUND_DIRS
		FOUND_DIRS=$(find ./feeds/luci/ ./feeds/packages/ -maxdepth 3 -type d -iname "*$NAME*" 2>/dev/null || true)
		if [ -n "$FOUND_DIRS" ]; then
			while IFS= read -r DIR; do
				[ -n "$DIR" ] || continue
				rm -rf "$DIR"
				echo "Removed duplicate feed dir: $DIR"
			done <<< "$FOUND_DIRS"
		fi
	done

	rm -rf "$REPO_PATH"
	git clone --depth=1 --single-branch --branch "$PKG_BRANCH" "https://github.com/$PKG_REPO.git" "$REPO_PATH"

	if [[ "$PKG_SPECIAL" == "pkg" ]]; then
		find "$REPO_PATH"/ -mindepth 1 -maxdepth 3 -type d -iname "*$PKG_NAME*" -prune -exec cp -rf {} ./package/ \;
		rm -rf "$REPO_PATH"
	fi
	find ./package/feeds/ -xtype l -delete 2>/dev/null || true
}

# 1. NSS 硬件流控脚本 (只安装 nss-zk.qos；LuCI 中队列规则须选 fq_codel、脚本选 nss-zk.qos，接口勿绑 pppoe-wan)
UPDATE_PACKAGE "sqm-scripts-nss" "qosmio/sqm-scripts-nss" "main"

# 2. Argon 主题（该仓库无 master/main，只有按 OpenWrt 版本命名的分支）
#    - openwrt-25.12        : 最新版主题，适配 25.12 之后的 LuCI JS 接口（快照 main 推荐）
#    - openwrt-25.12-legacy : 旧版结构，若新版在快照上白屏/报错可切到这个
#    临时切换：ARGON_BRANCH=openwrt-25.12-legacy ./Scripts/Packages.sh
#    默认不启用：Config/AX9000-NSS.txt 已关闭 argon 主题三件套；
#    如需使用，把 Config 中 luci-theme-argon / luci-app-argon-config /
#    luci-i18n-argon-config-zh-cn 改为 =y
# ARGON_BRANCH="${ARGON_BRANCH:-openwrt-25.12}"
# UPDATE_PACKAGE "argon" "sbwml/luci-theme-argon" "$ARGON_BRANCH"

# 3. OpenClash (提取 luci-app-openclash，编译时将通过 CONFIG_LUCI_APP_OPENCLASH_INCLUDE_CORE 自动内置 arm64 Mihomo 内核)
UPDATE_PACKAGE "luci-app-openclash" "vernesong/OpenClash" "dev" "pkg"

# 4. 打入 AX9000 专属补丁
echo "=== Applying AX9000 target & ath11k NSS roaming patches ==="
for p in "$GITHUB_WORKSPACE"/Patches/target/*.patch; do
	[ -f "$p" ] || continue
	git apply --verbose "$p"
done

mkdir -p ./package/kernel/mac80211/patches/nss/ath11k
cp -f "$GITHUB_WORKSPACE"/Patches/mac80211/nss/ath11k/*.patch ./package/kernel/mac80211/patches/nss/ath11k/

# 5. 修复 GnuTLS 自动探测宿主机 TPM2 导致缺库报错
GNUTLS_FILE="./feeds/packages/libs/gnutls/Makefile"
if [ -f "$GNUTLS_FILE" ] && ! grep -q -- '--without-tpm2' "$GNUTLS_FILE"; then
	sed -i '/package.mk/a CONFIGURE_ARGS += --without-tpm2' "$GNUTLS_FILE"
	echo "Applied GnuTLS --without-tpm2 fix"
fi

# 6. 美化 Argon 默认配置
# ARGON_CFG="./package/luci-theme-argon/luci-app-argon-config/root/etc/config/argon"
# if [ -f "$ARGON_CFG" ]; then
# 	sed -i "s/primary '.*'/primary '#31a1a1'/g; s/'0.2'/'0.5'/g; s/'600'/'normal'/g" "$ARGON_CFG"
# fi

# 7. 若当前源码缺少 core libffi（2026-10 迁移过渡期保护），自动回填
if [ ! -e ./package/libs/libffi ] && [ ! -e ./feeds/packages/libs/libffi ]; then
	echo "Backfilling package/libs/libffi from immortalwrt..."
	git init -q /tmp/libffi-src
	git -C /tmp/libffi-src fetch -q --depth=1 https://github.com/immortalwrt/immortalwrt.git 1c2d58530e7dc037db5d1db781de6bf259c90a95
	git -C /tmp/libffi-src archive FETCH_HEAD package/libs/libffi | tar -x
	rm -rf /tmp/libffi-src
fi
