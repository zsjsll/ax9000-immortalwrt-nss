#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 03：第三方包与目标补丁 —— 吸收旧 Scripts/Packages.sh 与
# .github/scripts/prepare-i2c-tools.sh。
# 环境变量：WRT_DIR；SKIP_PACKAGES=1 跳过；ARGON_BRANCH 可覆盖 Argon 分支。
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

if [ "${SKIP_PACKAGES:-0}" -eq 1 ]; then
	log "已指定 SKIP_PACKAGES，跳过第三方包与补丁"
	exit 0
fi

# 幂等判断：第三方包目录或目标补丁未就绪时才执行（重复调用直接跳过）
need_packages=0
[ -d "$WRT_DIR/package/sqm-scripts-nss" ]    || need_packages=1
[ -d "$WRT_DIR/package/luci-app-openclash" ] || need_packages=1
for p in "$AX9000_ROOT"/Patches/target/*.patch; do
	[ -f "$p" ] || continue
	if git -C "$WRT_DIR" apply --check "$p" >/dev/null 2>&1; then
		need_packages=1
	fi
done

if [ "$need_packages" -eq 0 ]; then
	log "第三方包与补丁已就绪，跳过"
	exit 0
fi

log "执行第三方包克隆与补丁应用"
export GIT_TERMINAL_PROMPT=0
export GIT_HTTP_LOW_SPEED_LIMIT=1000
export GIT_HTTP_LOW_SPEED_TIME=60

cd "$WRT_DIR"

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

# 2. Argon 主题（默认不启用；如需使用把 Config 中 argon 三件套改为 =y，
#    必要时 ARGON_BRANCH=openwrt-25.12-legacy 切旧版结构）
# ARGON_BRANCH="${ARGON_BRANCH:-openwrt-25.12}"
# UPDATE_PACKAGE "argon" "sbwml/luci-theme-argon" "$ARGON_BRANCH"

# 3. OpenClash (提取 luci-app-openclash，编译时将通过 CONFIG_LUCI_APP_OPENCLASH_INCLUDE_CORE 自动内置 arm64 Mihomo 内核)
UPDATE_PACKAGE "luci-app-openclash" "vernesong/OpenClash" "dev" "pkg"

# 4. 打入 AX9000 专属补丁
echo "=== Applying AX9000 target & ath11k NSS roaming patches ==="
for p in "$AX9000_ROOT"/Patches/target/*.patch; do
	[ -f "$p" ] || continue
	git apply --verbose "$p"
done

mkdir -p ./package/kernel/mac80211/patches/nss/ath11k
cp -f "$AX9000_ROOT"/Patches/mac80211/nss/ath11k/*.patch ./package/kernel/mac80211/patches/nss/ath11k/

# 5. 修复 GnuTLS 自动探测宿主机 TPM2 导致缺库报错
GNUTLS_FILE="./feeds/packages/libs/gnutls/Makefile"
if [ -f "$GNUTLS_FILE" ] && ! grep -q -- '--without-tpm2' "$GNUTLS_FILE"; then
	sed -i '/package.mk/a CONFIGURE_ARGS += --without-tpm2' "$GNUTLS_FILE"
	echo "Applied GnuTLS --without-tpm2 fix"
fi

# 6. 若当前源码缺少 core libffi（2026-10 迁移过渡期保护），自动回填
if [ ! -e ./package/libs/libffi ] && [ ! -e ./feeds/packages/libs/libffi ]; then
	echo "Backfilling package/libs/libffi from immortalwrt..."
	git init -q /tmp/libffi-src
	git -C /tmp/libffi-src fetch -q --depth=1 https://github.com/immortalwrt/immortalwrt.git 1c2d58530e7dc037db5d1db781de6bf259c90a95
	git -C /tmp/libffi-src archive FETCH_HEAD package/libs/libffi | tar -x
	rm -rf /tmp/libffi-src
fi

# 7. i2c-tools 修正（吸收自 .github/scripts/prepare-i2c-tools.sh；失败可忽略）
I2C_MAKEFILE="./feeds/packages/utils/i2c-tools/Makefile"
if [ -f "$I2C_MAKEFILE" ]; then
	if ! grep -Fqx 'PKG_CONFIG_DEPENDS:=CONFIG_PACKAGE_python3-smbus' "$I2C_MAKEFILE"; then
		sed -i \
			-e 's/^PKG_BUILD_DEPENDS:=python-setuptools\/host$/PKG_CONFIG_DEPENDS:=CONFIG_PACKAGE_python3-smbus\nPKG_BUILD_DEPENDS:=PACKAGE_python3-smbus:python-setuptools\/host/' \
			-e 's/^\t$(call Py3Build\/Compile)$/\t$(if $(CONFIG_PACKAGE_python3-smbus),$(call Py3Build\/Compile))/' \
			-e 's/^\t$(call Py3Build\/Install)$/\t$(if $(CONFIG_PACKAGE_python3-smbus),$(call Py3Build\/Install))/' \
			-e 's/^  DEPENDS:=+libi2c +python3-light$/  DEPENDS:=+libi2c +PACKAGE_python3-smbus:python3-light/' \
			"$I2C_MAKEFILE" || true
	fi
fi

log "第三方包与补丁就绪"