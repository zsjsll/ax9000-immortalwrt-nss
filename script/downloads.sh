#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 第三方下载共享库（被 05_download.sh 与 10_repack.sh source，不独立执行）。
# 提供：gh_api / repo_slug / resolve_smartdns_asset_url /
#       download_mihomo_to / download_smartdns_ui_to /
#       resolve_gately_tag / download_gately_assets /
#       resolve_momo_tag / download_momo_assets / download_singbox_apk /
#       fetch_daeuniverse_apk / download_honk_assets
# 依赖 common.sh 已 source（CACHE_DIR、log/warn、AX9000_ROOT）。

gh_api() {
	local url="$1"
	if [ -n "${GITHUB_TOKEN:-}" ]; then
		curl -fsSL --connect-timeout 20 \
			-H "Authorization: Bearer $GITHUB_TOKEN" \
			-H "Accept: application/vnd.github+json" "$url"
	else
		curl -fsSL --connect-timeout 20 \
			-H "Accept: application/vnd.github+json" "$url"
	fi
}

repo_slug() {
	local url
	url=$(git -C "$AX9000_ROOT" remote get-url origin 2>/dev/null || true)
	case "$url" in
		https://github.com/*.git) printf '%s\n' "${url#https://github.com/}" | sed 's/\.git$//' ;;
		git@github.com:*.git)     printf '%s\n' "${url#git@github.com:}" | sed 's/\.git$//' ;;
		https://github.com/*)     printf '%s\n' "${url#https://github.com/}" ;;
		git@github.com:*)         printf '%s\n' "${url#git@github.com:}" ;;
		*) return 1 ;;
	esac
}

# SmartDNS 发布包地址解析：
#   1) 匿名 API（60 次/小时）
#   2) 有 GITHUB_TOKEN 时认证 API（5000 次/小时）
#   3) 不访问 API：releases/latest 302 重定向 + expanded_assets 网页资产列表
# 仓库曾从 pymumu/smartdns 迁移至 smartdns/smartdns，故路径不写死仓库名
resolve_smartdns_asset_url() {
	if command -v jq >/dev/null 2>&1; then
		local api_url
		api_url=$(curl -fsSL --connect-timeout 15 \
			-H "Accept: application/vnd.github+json" \
			"https://api.github.com/repos/smartdns/smartdns/releases/latest" 2>/dev/null \
			| jq -r '.assets[]? | select(.name | test("aarch64-linux-all\\.tar\\.gz$")) | .browser_download_url' 2>/dev/null \
			| head -n 1)
		if [ -n "$api_url" ] && [ "$api_url" != "null" ]; then
			printf '%s\n' "$api_url"
			return 0
		fi

		if [ -n "${GITHUB_TOKEN:-}" ]; then
			api_url=$(curl -fsSL --connect-timeout 15 \
				-H "Authorization: Bearer $GITHUB_TOKEN" \
				-H "Accept: application/vnd.github+json" \
				"https://api.github.com/repos/smartdns/smartdns/releases/latest" 2>/dev/null \
				| jq -r '.assets[]? | select(.name | test("aarch64-linux-all\\.tar\\.gz$")) | .browser_download_url' 2>/dev/null \
				| head -n 1)
			if [ -n "$api_url" ] && [ "$api_url" != "null" ]; then
				printf '%s\n' "$api_url"
				return 0
			fi
		fi
	fi

	local tag
	tag=$(curl -fsSL -o /dev/null -w '%{url_effective}' \
		"https://github.com/smartdns/smartdns/releases/latest" 2>/dev/null \
		| sed -n 's#.*/tag/##p')
	[ -n "$tag" ] || return 1

	local asset
	asset=$(curl -fsSL "https://github.com/smartdns/smartdns/releases/expanded_assets/${tag}" 2>/dev/null \
		| grep -oE "/[^\"']+/[^\"']+/releases/download/[^\"']*aarch64-linux-all\\.tar\\.gz" \
		| head -n 1)
	[ -n "$asset" ] || return 1

	printf 'https://github.com%s\n' "$asset"
}

# mihomo (OpenClash Meta) 内核 → <dest>；带 .cache 缓存；失败仅警告
download_mihomo_to() {
	local dest="$1"
	local cache="$CACHE_DIR/clash_meta"
	mkdir -p "$(dirname "$dest")"
	if [ -x "$cache" ]; then
		install -m 0755 "$cache" "$dest"
		log "mihomo 内核来自缓存：$cache"
		return 0
	fi
	local tmp url
	tmp="$(mktemp -d)"
	url="https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-arm64.tar.gz"
	if curl -fSL --connect-timeout 30 --retry 3 "$url" -o "$tmp/meta.tar.gz" \
		&& tar -xzf "$tmp/meta.tar.gz" -C "$tmp" clash; then
		install -m 0755 "$tmp/clash" "$cache"
		install -m 0755 "$cache" "$dest"
		log "mihomo 内核已就位（已缓存）：$dest"
	else
		warn "mihomo 内核下载失败，本次固件将不带内置 Meta 内核"
	fi
	rm -rf "$tmp"
}

# SmartDNS UI（smartdns_ui.so + wwwroot）→ <so> <www>；带 .cache 缓存；失败仅警告
download_smartdns_ui_to() {
	local so="$1" www="$2"
	local cache_so="$CACHE_DIR/smartdns_ui.so"
	local cache_www="$CACHE_DIR/smartdns-wwwroot"
	mkdir -p "$(dirname "$so")" "$(dirname "$www")"
	if [ -f "$cache_so" ] && [ -d "$cache_www" ]; then
		install -m 0755 "$cache_so" "$so"
		rm -rf "$www"
		cp -rf "$cache_www" "$www"
		log "SmartDNS UI 来自缓存"
		return 0
	fi
	local url tmp
	if ! url=$(resolve_smartdns_asset_url); then
		warn "无法解析 SmartDNS 发布包地址（匿名/认证 API 均被限流，且网页资产列表解析失败）"
		warn "可 export GITHUB_TOKEN=<token> 后重试，或手动下载 aarch64-linux-all 包后放置：$so 与 $www"
		return 0
	fi
	log "SmartDNS 下载地址：$url"
	tmp="$(mktemp -d)"
	if curl -fSL --connect-timeout 30 --retry 3 "$url" -o "$tmp/sdns.tar.gz" \
		&& tar -xzf "$tmp/sdns.tar.gz" -C "$tmp"; then
		install -m 0755 "$tmp/smartdns/usr/local/lib/smartdns/smartdns_ui.so" "$so"
		install -m 0755 "$so" "$cache_so"
		rm -rf "$www" "$cache_www"
		cp -rf "$tmp/smartdns/usr/share/smartdns/wwwroot" "$www"
		cp -rf "$www" "$cache_www"
		log "SmartDNS UI 已就位（已缓存）"
	else
		warn "SmartDNS UI 下载/解压失败，跳过"
	fi
	rm -rf "$tmp"
}

resolve_gately_tag() {
	if [ -n "${GATELY_TAG:-}" ]; then
		printf '%s\n' "$GATELY_TAG"
		return 0
	fi
	local tag=""
	if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
		tag=$(gh release view -R wangwanjie/gately --json tagName -q .tagName 2>/dev/null || true)
	fi
	if [ -z "$tag" ] && command -v jq >/dev/null 2>&1; then
		tag=$(gh_api "https://api.github.com/repos/wangwanjie/gately/releases/latest" 2>/dev/null \
			| jq -r '.tag_name // empty' 2>/dev/null || true)
	fi
	if [ -z "$tag" ] || [ "$tag" = "null" ]; then
		tag=$(curl -fsSL --connect-timeout 15 -o /dev/null -w '%{url_effective}' \
			"https://github.com/wangwanjie/gately/releases/latest" 2>/dev/null \
			| sed -n 's#.*/tag/##p' || true)
	fi
	[ -n "$tag" ] || return 1
	printf '%s\n' "$tag"
}

# Gately 最新官方 OpenWrt 包（arm64 本体 + 架构无关 LuCI 插件）→ <pkgdir>；带 .cache 缓存
download_gately_assets() {
	local pkgdir="$1" tag cache urls u
	tag="$(resolve_gately_tag)" || return 1
	cache="$CACHE_DIR/gately/$tag"
	mkdir -p "$cache" "$pkgdir"

	if ! ls "$cache"/gately_*_openwrt_arm64.apk >/dev/null 2>&1 \
		|| ! ls "$cache"/luci-app-gately_*_openwrt_all.apk >/dev/null 2>&1; then
		log "Gately 版本：$tag（下载到缓存：$cache）"
		if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
			gh release download "$tag" -R wangwanjie/gately \
				-p "gately_*_openwrt_arm64.apk" \
				-p "luci-app-gately_*_openwrt_all.apk" \
				-D "$cache" --clobber || return 1
		else
			urls=""
			if command -v jq >/dev/null 2>&1; then
				urls=$(gh_api "https://api.github.com/repos/wangwanjie/gately/releases/tags/$tag" 2>/dev/null \
					| jq -r '.assets[]? | select(.name | test("^(gately_.*_openwrt_arm64|luci-app-gately_.*_openwrt_all)\\.apk$")) | .browser_download_url' 2>/dev/null || true)
			fi
			if [ -z "$urls" ]; then
				urls="https://github.com/wangwanjie/gately/releases/download/$tag/gately_${tag}_openwrt_arm64.apk
https://github.com/wangwanjie/gately/releases/download/$tag/luci-app-gately_${tag}_openwrt_all.apk"
			fi
			while IFS= read -r u; do
				[ -n "$u" ] || continue
				curl -fSL --connect-timeout 30 --retry 3 -o "$cache/$(basename "$u")" "$u" || return 1
			done <<< "$urls"
		fi
	fi

	ls "$cache"/gately_*_openwrt_arm64.apk >/dev/null 2>&1 || return 1
	ls "$cache"/luci-app-gately_*_openwrt_all.apk >/dev/null 2>&1 || return 1
	cp -f "$cache"/gately_*_openwrt_arm64.apk "$pkgdir"/
	cp -f "$cache"/luci-app-gately_*_openwrt_all.apk "$pkgdir"/
	log "Gately 已就位（$tag）"
}

resolve_momo_tag() {
	if [ -n "${MOMO_TAG:-}" ]; then
		printf '%s\n' "$MOMO_TAG"
		return 0
	fi
	local tag=""
	if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
		tag=$(gh release view -R nikkinikki-org/OpenWrt-momo --json tagName -q .tagName 2>/dev/null || true)
	fi
	if [ -z "$tag" ] && command -v jq >/dev/null 2>&1; then
		tag=$(gh_api "https://api.github.com/repos/nikkinikki-org/OpenWrt-momo/releases/latest" 2>/dev/null \
			| jq -r '.tag_name // empty' 2>/dev/null || true)
	fi
	if [ -z "$tag" ] || [ "$tag" = "null" ]; then
		tag=$(curl -fsSL --connect-timeout 15 -o /dev/null -w '%{url_effective}' \
			"https://github.com/nikkinikki-org/OpenWrt-momo/releases/latest" 2>/dev/null \
			| sed -n 's#.*/tag/##p' || true)
	fi
	[ -n "$tag" ] || return 1
	printf '%s\n' "$tag"
}

# momo（sing-box 透明代理插件）OpenWrt 包 → <pkgdir>；带 .cache 缓存。
# Release 资产是 feed 目录 tar.gz（含 momo / luci-app-momo / luci-i18n-momo-zh-cn 三个 apk）。
# 分支后缀固定 SNAPSHOT：本项目基于 ImmortalWrt main（SNAPSHOT），apk 与底座同源。
download_momo_assets() {
	local pkgdir="$1" tag cache tarball url
	tag="$(resolve_momo_tag)" || return 1
	cache="$CACHE_DIR/momo/$tag"
	mkdir -p "$cache" "$pkgdir"
	tarball="$cache/momo_aarch64_cortex-a53-SNAPSHOT.tar.gz"

	if [ ! -s "$tarball" ]; then
		log "momo 版本：$tag（下载到缓存：$cache）"
		url="https://github.com/nikkinikki-org/OpenWrt-momo/releases/download/$tag/momo_aarch64_cortex-a53-SNAPSHOT.tar.gz"
		curl -fSL --connect-timeout 30 --retry 3 -o "$tarball" "$url" || { rm -f "$tarball"; return 1; }
	fi

	if ! tar -xzf "$tarball" -C "$cache" --wildcards './*.apk' 2>/dev/null; then
		return 1
	fi
	ls "$cache"/momo-*-r*.apk >/dev/null 2>&1 \
		&& ls "$cache"/luci-app-momo-*-r*.apk >/dev/null 2>&1 || return 1
	cp -f "$cache"/momo-*-r*.apk "$cache"/luci-app-momo-*-r*.apk "$pkgdir"/
	# 中文语言包可选存在，缺失不算失败
	cp -f "$cache"/luci-i18n-momo-zh-cn-*.apk "$pkgdir"/ 2>/dev/null || true
	log "momo 已就位（$tag：momo + luci-app-momo + 中文语言包）"
}

# 从 ImmortalWrt snapshots 源拉取匹配正则的最新 apk → <pkgdir>；带 .cache 缓存
# feed 默认为 packages/，传第二参数可指定其它 feed（如 base 的 flock 包）
fetch_snapshot_apk() {
	local pkgdir="$1" regex="$2" feeddir="${3:-packages}" file cache url
	feed="https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/$feeddir/"
	cache="$CACHE_DIR/snapshots-pkgs"
	mkdir -p "$cache" "$pkgdir"

	file=$(curl -fsSL --connect-timeout 20 "$feed" 2>/dev/null \
		| grep -oE '"[^"]+\.apk"' | tr -d '"' \
		| grep -E "$regex" | sort -V | tail -n 1)
	[ -n "$file" ] || return 1

	if [ ! -s "$cache/$file" ]; then
		log "下载 $file（来源 snapshots packages 源）"
		url="$feed$file"
		curl -fSL --connect-timeout 30 --retry 3 -o "$cache/$file" "$url" || { rm -f "$cache/$file"; return 1; }
	fi
	cp -f "$cache/$file" "$pkgdir"/
	log "$file 已就位"
}

# sing-box 内核 apk（momo 运行必需，要求 ≥1.12）→ <pkgdir>；带 .cache 缓存。
# momo 官方 feed 不含 sing-box，从 ImmortalWrt snapshots packages 源拉取（与底座同架构同源）。
download_singbox_apk() {
	local pkgdir="$1"
	fetch_snapshot_apk "$pkgdir" '^sing-box-[0-9]' || return 1
	# sing-box 依赖 libcronet（NaiveProxy 网络栈；ImmortalWrt 编译默认开启 naive outbound），
	# ImageBuilder 底座不自带，需一并拉取（libcronet 自身无额外运行时依赖）
	fetch_snapshot_apk "$pkgdir" '^libcronet-[0-9]' || return 1
}

# 从 daeuniverse 官方 feed（dae/honk 软件源）拉取匹配正则的最新 apk → <pkgdir>；带 .cache 缓存。
# 源只有 25.12 分支；官方文档明确"ImmortalWrt 只需架构相符"，故用 aarch64_cortex-a53 目录。
# 注意：文件名可能含 ~（如 luci-app-honk-26.321.09425~739e580.apk），glob 与引号已处理。
fetch_daeuniverse_apk() {
	local pkgdir="$1" regex="$2" feed file cache url
	feed="https://openwrt.daeuniverse.org/25.12/packages/aarch64_cortex-a53/"
	cache="$CACHE_DIR/daeuniverse-pkgs"
	mkdir -p "$cache" "$pkgdir"

	file=$(curl -fsSL --connect-timeout 20 "$feed" 2>/dev/null \
		| grep -oE '"[^"]+\.apk"' | tr -d '"' \
		| grep -E "$regex" | sort -V | tail -n 1)
	[ -n "$file" ] || return 1

	if [ ! -s "$cache/$file" ]; then
		log "下载 $file（来源 daeuniverse feed）"
		url="$feed$file"
		curl -fSL --connect-timeout 30 --retry 3 -o "$cache/$file" "$url" || { rm -f "$cache/$file"; return 1; }
	fi
	cp -f "$cache/$file" "$pkgdir"/
	log "$file 已就位"
}

# honk（eBPF 透明代理，需内核 ≥6.12 与内核 BTF）全套 → <pkgdir>；带 .cache 缓存。
# 从官方 feed 拉取：honk（本体）+ luci-app-honk + luci-lib-daeuniverse
#   + 中文语言包（可选）+ honk-geodata（地理数据空包）
#   + vmlinux-btf-builtin（空包，虚拟提供 vmlinux-btf：ImmortalWrt 内核自带 BTF，
#     /sys/kernel/btf/vmlinux 存在，无需官方按内核编译的 vmlinux-btf）
# IB 底座缺失的依赖再从 snapshots 源补拉：
#   flock（只在 base feed 提供，snapshots packages/ 目录没有）、
#   coreutils + coreutils-timeout（luci-lib-daeuniverse 运行时依赖，
#     snapshots 已按命令拆分为 coreutils-<cmd>-*.apk 系列包）、
#   v2ray-geoip / v2ray-geosite（honk-geodata 依赖的数据包）。
download_honk_assets() {
	local pkgdir="$1"
	fetch_daeuniverse_apk "$pkgdir" '^honk-[0-9]' || return 1
	fetch_daeuniverse_apk "$pkgdir" '^luci-app-honk-[0-9]' || return 1
	fetch_daeuniverse_apk "$pkgdir" '^luci-lib-daeuniverse-[0-9]' || return 1
	# 中文语言包可选存在，缺失不算失败
	fetch_daeuniverse_apk "$pkgdir" '^luci-i18n-daeuniverse-zh-cn-[0-9]' || true
	fetch_daeuniverse_apk "$pkgdir" '^honk-geodata-[0-9]' || return 1
	fetch_daeuniverse_apk "$pkgdir" '^vmlinux-btf-builtin-[0-9]' || return 1
	fetch_snapshot_apk "$pkgdir" '^flock-[0-9]' base || return 1
	fetch_snapshot_apk "$pkgdir" '^coreutils-[0-9]' || return 1
	fetch_snapshot_apk "$pkgdir" '^coreutils-timeout-[0-9]' || return 1
	fetch_snapshot_apk "$pkgdir" '^v2ray-geoip-[0-9]' || return 1
	fetch_snapshot_apk "$pkgdir" '^v2ray-geosite-[0-9]' || return 1
	log "honk 已就位（honk + luci-app-honk + luci-lib-daeuniverse + 中文语言包 + 地理数据 + vmlinux-btf-builtin 及补拉依赖）"
}