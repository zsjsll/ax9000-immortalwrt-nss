#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 10：ImageBuilder 极速重打包（不重编内核，约 3 分钟）。
# ImageBuilder 定位优先级：
#   1. IB_DIR      —— 已解压目录（复用，会清掉其 bin/tmp）
#   2. IB_ARCHIVE  —— 指定压缩包（解压到 .cache/repack-ib.XXXXXX，KEEP_WORK=1 时保留）
#   3. 本地查找    —— 产物目录与 wrt/bin 下最新 *imagebuilder*.tar.zst
#   4. DOWNLOAD_IB=1（可配 IB_RELEASE）—— 从 GitHub Releases 下载
# 环境变量：IB_DIR IB_ARCHIVE IB_RELEASE DOWNLOAD_IB INCLUDE_GATELY(0 跳过)
#   GATELY_TAG INCLUDE_MOMO(0 跳过) MOMO_TAG INCLUDE_HONK(0 跳过)
#   EXTRA_PACKAGES ALLOW_REMOTE_PACKAGES KEEP_WORK OUT_DIR
# 写出状态：FINAL_PKGS
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
# shellcheck source=../downloads.sh
source "$_STEP_DIR/../downloads.sh"
step_init

[ -f "$CONFIG_SEED" ] || die "未找到编译配置：$CONFIG_SEED"

BASE_CMDS=(make gawk git zstd tar xz curl patch perl python3 rsync unzip file bc)
MISSING=()
for c in "${BASE_CMDS[@]}"; do
	command -v "$c" >/dev/null 2>&1 || MISSING+=("$c")
done
if [ "${#MISSING[@]}" -gt 0 ]; then
	warn "缺少命令：${MISSING[*]}"
	die "请先补齐依赖（apt 包见 README）"
fi

INCLUDE_GATELY="${INCLUDE_GATELY:-1}"
INCLUDE_MOMO="${INCLUDE_MOMO:-1}"
INCLUDE_HONK="${INCLUDE_HONK:-1}"
ALLOW_REMOTE_PACKAGES="${ALLOW_REMOTE_PACKAGES:-0}"
KEEP_WORK="${KEEP_WORK:-0}"
EXTRA_PACKAGES="${EXTRA_PACKAGES:-}"

# ---------------------------------------------------------------------------
# 1. 定位并准备 ImageBuilder
# ---------------------------------------------------------------------------
find_default_ib() {
	local c f
	for c in "$(resolve_out_dir)" "$WRT_DIR/bin/targets/qualcommax/ipq807x"; do
		[ -d "$c" ] || continue
		f=$(ls -t "$c"/*imagebuilder*.tar.zst 2>/dev/null | head -n 1 || true)
		if [ -n "$f" ]; then
			printf '%s\n' "$f"
			return 0
		fi
	done
	return 1
}

download_ib_from_release() {
	local slug tag="" dest url
	slug="$(repo_slug)" || die "无法从 git remote 解析仓库地址，请指定 IB_ARCHIVE/IB_DIR"
	dest="$CACHE_DIR/ib-download"
	mkdir -p "$dest"

	if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
		if [ -n "${IB_RELEASE:-}" ]; then
			tag="$IB_RELEASE"
		else
			while IFS= read -r t; do
				[ -n "$t" ] || continue
				if grep -q 'imagebuilder' < <(gh release view "$t" -R "$slug" --json assets --jq '.assets[].name' 2>/dev/null); then
					tag="$t"
					break
				fi
			done < <(gh release list -R "$slug" --limit 20 --json tagName -q '.[].tagName' 2>/dev/null)
		fi
		[ -n "$tag" ] || die "未在 Releases 中找到包含 imagebuilder 的版本，请先完成一次完整编译"
		log "从 GitHub Releases 下载 ImageBuilder：$slug $tag"
		gh release download "$tag" -R "$slug" -p "*imagebuilder*" -D "$dest" --clobber
	else
		local json
		if [ -n "${IB_RELEASE:-}" ]; then
			json=$(gh_api "https://api.github.com/repos/$slug/releases/tags/$IB_RELEASE") \
				|| die "无法访问 GitHub API（可设置 GITHUB_TOKEN）"
			url=$(printf '%s' "$json" | jq -r '.assets[]? | select(.name | test("imagebuilder")) | .browser_download_url' 2>/dev/null | head -n 1)
		else
			json=$(gh_api "https://api.github.com/repos/$slug/releases?per_page=30") \
				|| die "无法访问 GitHub API（可设置 GITHUB_TOKEN）"
			url=$(printf '%s' "$json" | jq -r '.[] | select(.assets | map(.name) | join(" ") | test("imagebuilder")) | .assets[] | select(.name | test("imagebuilder")) | .browser_download_url' 2>/dev/null | head -n 1)
		fi
		[ -n "$url" ] && [ "$url" != "null" ] || die "未在 Releases 中找到包含 imagebuilder 的版本，请先完成一次完整编译"
		log "从 GitHub Releases 下载 ImageBuilder：$url"
		curl -fSL --connect-timeout 30 --retry 3 -o "$dest/$(basename "$url")" "$url" \
			|| die "ImageBuilder 下载失败"
	fi

	ls -t "$dest"/*imagebuilder*.tar.zst 2>/dev/null | head -n 1
}

IB=""
WORK_IB=""
if [ -n "${IB_DIR:-}" ]; then
	[ -d "$IB_DIR" ] || die "指定的 ImageBuilder 目录不存在：$IB_DIR"
	IB="$(cd "$IB_DIR" && pwd)"
	[ -f "$IB/Makefile" ] || die "目录不是有效的 ImageBuilder（缺少 Makefile）：$IB"
	log "使用已解压的 ImageBuilder 目录：$IB"
elif [ -n "${IB_ARCHIVE:-}" ]; then
	[ -f "${IB_ARCHIVE}" ] || die "指定的 ImageBuilder 压缩包不存在：$IB_ARCHIVE"
	log "使用指定的 ImageBuilder 压缩包：$IB_ARCHIVE"
elif [ "${DOWNLOAD_IB:-0}" -eq 1 ]; then
	IB_ARCHIVE="$(download_ib_from_release)" || true
	[ -n "$IB_ARCHIVE" ] && [ -f "$IB_ARCHIVE" ] || die "ImageBuilder 下载失败"
else
	IB_ARCHIVE="$(find_default_ib)" \
		|| die "未找到本地 ImageBuilder（产物目录或 wrt/bin 下的 *imagebuilder*.tar.zst）。请先完成一次完整编译，或设 DOWNLOAD_IB=1 从 Releases 下载。"
	log "自动选择本地最新 ImageBuilder：$IB_ARCHIVE"
fi

if [ -z "$IB" ]; then
	mkdir -p "$CACHE_DIR"
	WORK_IB="$(mktemp -d "$CACHE_DIR/repack-ib.XXXXXX")"
	if [ "$KEEP_WORK" -eq 0 ]; then
		trap '[ -n "${WORK_IB:-}" ] && rm -rf "$WORK_IB" || true' EXIT
	fi
	log "解压 ImageBuilder 到：$WORK_IB"
	tar -I zstd -xf "$IB_ARCHIVE" --strip-components=1 -C "$WORK_IB"
	[ -f "$WORK_IB/Makefile" ] || die "ImageBuilder 解压后缺少 Makefile，压缩包可能不完整"
	IB="$WORK_IB"
else
	# 复用目录时清掉上次的产物与临时文件，避免旧镜像被一起收集
	rm -rf "${IB:?}/bin" "${IB:?}/tmp"
fi

log "配置 ImageBuilder：关闭签名校验以安装未签名第三方包"
sed -i 's/^CONFIG_SIGNATURE_CHECK=y/# CONFIG_SIGNATURE_CHECK is not set/' "$IB/.config"

# 默认只用 ImageBuilder 自带的本地包（与完整编译同源）。ALLOW_REMOTE_PACKAGES=1 时
# 从官方 snapshots 拉取未编译过的纯应用层包。
if [ "$ALLOW_REMOTE_PACKAGES" -eq 1 ]; then
	log "允许从官方 snapshots 拉取未编译的额外包（ALLOW_REMOTE_PACKAGES=1）"
	sed -i 's/^CONFIG_IB_STANDALONE=y/# CONFIG_IB_STANDALONE is not set/' "$IB/.config"
	cat > "$IB/repositories" <<'EOF'
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/base/packages.adb
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/luci/packages.adb
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/packages/packages.adb
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/routing/packages.adb
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/telephony/packages.adb
EOF
else
	# 确保为独立本地模式（IB_DIR 复用时可能被上一次运行改过）
	if ! grep -q '^CONFIG_IB_STANDALONE=y$' "$IB/.config"; then
		sed -i 's/^# CONFIG_IB_STANDALONE is not set$/CONFIG_IB_STANDALONE=y/' "$IB/.config"
		grep -q '^CONFIG_IB_STANDALONE=y$' "$IB/.config" || echo 'CONFIG_IB_STANDALONE=y' >> "$IB/.config"
	fi
	rm -f "$IB/repositories"
fi

# ---------------------------------------------------------------------------
# 2. 准备本地包（Packages/ + Gately + momo/sing-box）
# ---------------------------------------------------------------------------
mkdir -p "$IB/packages"
# IB_DIR 复用时清掉上次残留的第三方包，避免多版本混入
rm -f "$IB"/packages/gately_*_openwrt_*.apk "$IB"/packages/luci-app-gately_*_openwrt_*.apk
rm -f "$IB"/packages/momo-*.apk "$IB"/packages/luci-app-momo-*.apk \
	"$IB"/packages/luci-i18n-momo-zh-cn-*.apk "$IB"/packages/sing-box-*.apk \
	"$IB"/packages/libcronet-*.apk
rm -f "$IB"/packages/honk-[0-9]*-r*.apk "$IB"/packages/honk-geodata-* \
	"$IB"/packages/luci-app-honk-*.apk "$IB"/packages/luci-lib-daeuniverse-*.apk \
	"$IB"/packages/luci-i18n-daeuniverse-zh-cn-*.apk \
	"$IB"/packages/vmlinux-btf-builtin-*.apk "$IB"/packages/flock-*.apk \
	"$IB"/packages/coreutils-[0-9]*.apk "$IB"/packages/coreutils-timeout-*.apk \
	"$IB"/packages/v2ray-geoip-*.apk "$IB"/packages/v2ray-geosite-*.apk

if [ -d "$AX9000_ROOT/Packages" ]; then
	log "合入仓库 Packages/ 目录下的预编译包"
	find "$AX9000_ROOT/Packages" -type f \( -name "*.apk" -o -name "*.ipk" \) -exec cp -f {} "$IB/packages/" \;
fi

GATELY_PKGS=""
if [ "$INCLUDE_GATELY" -eq 1 ]; then
	log "准备 Gately 官方 OpenWrt 包（arm64 本体 + luci-app-gately）..."
	download_gately_assets "$IB/packages" || die "Gately 包下载/准备失败（可设 INCLUDE_GATELY=0 跳过）"
	# 上游 apk 文件名非 name-version.apk 格式，按包名走索引会报错，以文件路径传给 PACKAGES
	GATELY_ARM64_APK=$(ls "$IB"/packages/gately_*_openwrt_arm64.apk 2>/dev/null | head -n 1 || true)
	GATELY_LUCI_APK=$(ls "$IB"/packages/luci-app-gately_*_openwrt_all.apk 2>/dev/null | head -n 1 || true)
	[ -n "$GATELY_ARM64_APK" ] && [ -n "$GATELY_LUCI_APK" ] || die "未找到已下载的 Gately apk 文件"
	GATELY_PKGS="./packages/$(basename "$GATELY_ARM64_APK") ./packages/$(basename "$GATELY_LUCI_APK")"
else
	log "已设 INCLUDE_GATELY=0：跳过 Gately 集成"
fi

MOMO_PKGS=""
if [ "$INCLUDE_MOMO" -eq 1 ]; then
	log "准备 momo（sing-box 透明代理插件）OpenWrt 包..."
	download_momo_assets "$IB/packages" || die "momo 包下载/准备失败（可设 INCLUDE_MOMO=0 跳过）"
	# sing-box 内核：momo 运行必需（≥1.12）。官方 feed 不提供，从 snapshots 源拉取
	download_singbox_apk "$IB/packages" || die "sing-box apk 下载失败（momo 依赖它运行，可设 INCLUDE_MOMO=0 跳过）"
	# 上游 apk 文件名非 name-version.apk 格式，按包名走索引会报错，以文件路径传给 PACKAGES
	MOMO_APKS=$(ls "$IB"/packages/momo-*-r*.apk "$IB"/packages/luci-app-momo-*-r*.apk \
		"$IB"/packages/luci-i18n-momo-zh-cn-*.apk "$IB"/packages/sing-box-1*.apk 2>/dev/null || true)
	[ -n "$MOMO_APKS" ] || die "未找到已下载的 momo/sing-box apk 文件"
	while IFS= read -r f; do
		[ -n "$f" ] || continue
		MOMO_PKGS="$MOMO_PKGS ./packages/$(basename "$f")"
	done <<< "$MOMO_APKS"
else
	log "已设 INCLUDE_MOMO=0：跳过 momo 集成"
fi

HONK_PKGS=""
if [ "$INCLUDE_HONK" -eq 1 ]; then
	log "准备 honk（eBPF 透明代理，需内核 ≥6.12 且自带 BTF）OpenWrt 包..."
	download_honk_assets "$IB/packages" || die "honk 包下载/准备失败（可设 INCLUDE_HONK=0 跳过）"
	# 上游 apk 以文件路径传给 PACKAGES（honk 依赖 vmlinux-btf，由 vmlinux-btf-builtin 空包虚拟提供）
	HONK_APKS=$(ls "$IB"/packages/honk-[0-9]*-r*.apk "$IB"/packages/honk-geodata-[0-9]*-r*.apk \
		"$IB"/packages/luci-app-honk-*.apk "$IB"/packages/luci-lib-daeuniverse-*.apk \
		"$IB"/packages/luci-i18n-daeuniverse-zh-cn-*.apk \
		"$IB"/packages/vmlinux-btf-builtin-*.apk "$IB"/packages/flock-*.apk \
		"$IB"/packages/coreutils-[0-9]*.apk "$IB"/packages/coreutils-timeout-*.apk \
		"$IB"/packages/v2ray-geoip-*.apk "$IB"/packages/v2ray-geosite-*.apk \
		2>/dev/null || true)
	[ -n "$HONK_APKS" ] || die "未找到已下载的 honk apk 文件"
	while IFS= read -r f; do
		[ -n "$f" ] || continue
		HONK_PKGS="$HONK_PKGS ./packages/$(basename "$f")"
	done <<< "$HONK_APKS"
else
	log "已设 INCLUDE_HONK=0：跳过 honk 集成"
fi

# ---------------------------------------------------------------------------
# 3. 准备 custom_files（Files/ + mihomo + SmartDNS UI + LAN 默认配置）
# ---------------------------------------------------------------------------
CUSTOM_FILES="$IB/custom_files"
rm -rf "$CUSTOM_FILES"
mkdir -p "$CUSTOM_FILES/etc/uci-defaults" "$CUSTOM_FILES/etc/openclash/core" \
	"$CUSTOM_FILES/usr/lib/smartdns" "$CUSTOM_FILES/usr/share/smartdns"

if [ -d "$AX9000_ROOT/Files" ]; then
	log "注入 Files/ 预置覆盖文件"
	cp -rf "$AX9000_ROOT/Files/." "$CUSTOM_FILES/"
	chmod +x "$CUSTOM_FILES"/usr/sbin/* "$CUSTOM_FILES"/etc/init.d/* "$CUSTOM_FILES"/etc/uci-defaults/* 2>/dev/null || true
fi

if cfg_is CONFIG_PACKAGE_luci-app-openclash && ! cfg_is CONFIG_LUCI_APP_OPENCLASH_INCLUDE_CORE; then
	download_mihomo_to "$CUSTOM_FILES/etc/openclash/core/clash_meta"
else
	log "未启用内置 mihomo 内核（或已使用 INCLUDE_CORE），跳过 mihomo 下载"
fi

if cfg_is CONFIG_PACKAGE_luci-app-smartdns || cfg_is CONFIG_PACKAGE_smartdns; then
	download_smartdns_ui_to \
		"$CUSTOM_FILES/usr/lib/smartdns/smartdns_ui.so" \
		"$CUSTOM_FILES/usr/share/smartdns/wwwroot"
else
	log "SmartDNS 未启用，跳过 SmartDNS UI 下载"
fi

cat > "$CUSTOM_FILES/etc/uci-defaults/95-ax9000-lan-defaults" <<EOF
uci -q batch <<UCIEOF
set network.lan.ipaddr='${WRT_IP}'
set network.lan.netmask='${WRT_NETMASK}'
set system.@system[0].hostname='${WRT_NAME}'
commit network
commit system
UCIEOF
exit 0
EOF
chmod +x "$CUSTOM_FILES/etc/uci-defaults/95-ax9000-lan-defaults"

# ---------------------------------------------------------------------------
# 4. 解析包列表并执行重打包
# ---------------------------------------------------------------------------
log "解析包列表：$CONFIG_SEED"
PKG_ADD=$(sed -n 's/^CONFIG_PACKAGE_\([^=]*\)=y$/\1/p' "$CONFIG_SEED" | grep -v '^dnsmasq_full_' | tr '\n' ' ')
PKG_DEL=$(sed -n 's/^# CONFIG_PACKAGE_\([^ ]*\) is not set$/-\1/p; s/^CONFIG_PACKAGE_\([^=]*\)=n$/-\1/p' "$CONFIG_SEED" | tr '\n' ' ')

# 过滤当前 ImageBuilder 本地不存在的包（Config 中已过时/改名的条目等），
# 避免 apk 解析世界时整体失败
FILTERED_PKG_ADD=""
for p in $PKG_ADD; do
	if ls "$IB"/packages/"$p"-*.apk >/dev/null 2>&1; then
		FILTERED_PKG_ADD="$FILTERED_PKG_ADD $p"
	else
		warn "包 $p 不在当前 ImageBuilder 中，本次已临时剔除"
	fi
done
PKG_ADD="$FILTERED_PKG_ADD"

FINAL_PKGS="$PKG_ADD $PKG_DEL $GATELY_PKGS $MOMO_PKGS $HONK_PKGS $EXTRA_PACKAGES"
state_set FINAL_PKGS "$FINAL_PKGS"
log "最终包列表：$FINAL_PKGS"

log "开始极速重打包（make image PROFILE=xiaomi_ax9000-stock）..."
mkdir -p "$IB/tmp"
(
	cd "$IB"
	make image PROFILE="xiaomi_ax9000-stock" PACKAGES="$FINAL_PKGS" FILES="./custom_files"
)

# ---------------------------------------------------------------------------
# 5. 收集产物到产物目录（merge：不删除已有的 ImageBuilder 底座等文件）
# ---------------------------------------------------------------------------
OUT_DIR="$(resolve_out_dir)"
IB_OUT="$IB/bin/targets/qualcommax/ipq807x"
[ -d "$IB_OUT" ] || die "未找到打包产物目录：$IB_OUT"
mkdir -p "$OUT_DIR"

COPIED=0
while IFS= read -r f; do
	[ -n "$f" ] || continue
	cp -f "$f" "$OUT_DIR/" && COPIED=$((COPIED + 1))
done < <(find "$IB_OUT" -maxdepth 1 -type f \( -name '*ax9000*' -o -name 'sha256sums' \) 2>/dev/null)

if [ "$COPIED" -gt 0 ]; then
	log "已复制 $COPIED 个重打包产物到：$OUT_DIR"
else
	warn "未在 $IB_OUT 找到重打包产物，请检查上方输出"
fi

print_out_banner "$OUT_DIR"
log "重打包完成：$STEP_LOG_FILE"