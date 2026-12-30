#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# AX9000 Full-NSS 本地极速重打包（ImageBuilder，不重编内核）
# 复现 .github/workflows/repack-ax9000-fast.yml 的 ImageBuilder 重打包链路：
#   - 复用本地已有的满血 NSS ImageBuilder（dist/ 或 wrt/bin 下的 *imagebuilder*.tar.zst），
#     或从 GitHub Releases 下载；
#   - 按 Config/AX9000-NSS.txt 解析包列表；
#   - 自动下载最新 Gately 官方 OpenWrt 包（arm64 本体 + luci-app-gately）集成进固件；
#   - 注入 Files/、mihomo 内核、SmartDNS UI 与 LAN 默认配置。
#
# 用法:
#   ./Scripts/Repack-Local.sh                   # 用本地最新 ImageBuilder 极速重打包
#   ./Scripts/Repack-Local.sh --download        # 本地没有 ImageBuilder 时从 Releases 下载
#   ./Scripts/Repack-Local.sh --ib <tar.zst>    # 指定 ImageBuilder 压缩包
#   ./Scripts/Repack-Local.sh --ib-dir <dir>    # 指定已解压的 ImageBuilder 目录（可复用）
#   ./Scripts/Repack-Local.sh --ib-release <tag># 指定从哪个 Release 下载 ImageBuilder
#   ./Scripts/Repack-Local.sh --no-gately       # 不集成 Gately
#   ./Scripts/Repack-Local.sh --gately-tag v0.8.2
#   ./Scripts/Repack-Local.sh --remote-packages # 允许从官方 snapshots 拉取未编译的额外包（默认只用本地 ImageBuilder 包）
#   ./Scripts/Repack-Local.sh --extra-packages "tailscale -luci-app-vsftpd"
#   ./Scripts/Repack-Local.sh --keep-work       # 保留解压出的临时 ImageBuilder 目录
#   ./Scripts/Repack-Local.sh --help
#
# 环境变量（也可写入仓库根 .env，已存在的环境变量优先）:
#   JOBS WRT_IP WRT_NETMASK WRT_NAME DIST_DIR CACHE_DIR GATELY_TAG GITHUB_TOKEN ALLOW_REMOTE_PACKAGES

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_SEED="$ROOT_DIR/Config/AX9000-NSS.txt"
WRT_DIR="$ROOT_DIR/wrt"
LOG_DIR="$ROOT_DIR/build-logs"
LOG_FILE="$LOG_DIR/local-repack-$(date +%Y%m%d-%H%M%S).log"

# 读取 <仓库根>/.env（可选；已存在的环境变量优先，.env 不会覆盖它们）
ENV_FILE="${ENV_FILE:-$ROOT_DIR/.env}"
if [ -f "$ENV_FILE" ]; then
	printf '\033[1;32m[%s]\033[0m 加载环境变量文件：%s\n' "$(date +%H:%M:%S)" "$ENV_FILE"
	while IFS= read -r line || [ -n "$line" ]; do
		line="${line%$'\r'}"
		case "$line" in
			''|'#'*) continue ;;
		esac
		line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/^export[[:space:]]\+//')"
		key="${line%%=*}"
		if [ "$key" = "$line" ]; then
			continue
		fi
		key="$(printf '%s' "$key" | tr -d '[:space:]')"
		[ -n "$key" ] || continue
		if [ -n "${!key:-}" ]; then
			continue
		fi
		val="${line#*=}"
		val="${val#\"}"; val="${val%\"}"
		val="${val#\'}"; val="${val%\'}"
		export "$key=$val"
	done < "$ENV_FILE"
fi

JOBS="${JOBS:-$(nproc)}"
WRT_IP="${WRT_IP:-192.168.31.1}"
WRT_NETMASK="${WRT_NETMASK:-255.255.255.0}"
WRT_NAME="${WRT_NAME:-ABC}"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
CACHE_DIR="${CACHE_DIR:-$ROOT_DIR/.cache}"
GATELY_TAG="${GATELY_TAG:-}"

IB_ARCHIVE="${IB_ARCHIVE:-}"
IB_DIR="${IB_DIR:-}"
IB_RELEASE="${IB_RELEASE:-}"
DOWNLOAD_IB=0
INCLUDE_GATELY="${INCLUDE_GATELY:-1}"
EXTRA_PACKAGES="${EXTRA_PACKAGES:-}"
KEEP_WORK=0
ALLOW_REMOTE_PACKAGES="${ALLOW_REMOTE_PACKAGES:-0}"

log()  { printf '\033[1;32m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { printf '\033[1;33m[警告]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[错误]\033[0m %s\n' "$*" >&2; exit 1; }
usage() {
	sed -n '/^# 用法:/,/^# 环境变量/p' "${BASH_SOURCE[0]}" \
		| sed 's/^# \{0,1\}//' | sed '$d'
}

need_arg() {
	[ "$2" -ge 2 ] || die "$1 需要一个参数"
}

while [ $# -gt 0 ]; do
	case "$1" in
		--ib)             need_arg "$1" $#; IB_ARCHIVE="$2"; shift 2 ;;
		--ib-dir)         need_arg "$1" $#; IB_DIR="$2"; shift 2 ;;
		--ib-release)     need_arg "$1" $#; IB_RELEASE="$2"; DOWNLOAD_IB=1; shift 2 ;;
		--download)       DOWNLOAD_IB=1; shift ;;
		--no-gately)      INCLUDE_GATELY=0; shift ;;
		--gately-tag)     need_arg "$1" $#; GATELY_TAG="$2"; shift 2 ;;
		--remote-packages) ALLOW_REMOTE_PACKAGES=1; shift ;;
		--extra-packages) need_arg "$1" $#; EXTRA_PACKAGES="$2"; shift 2 ;;
		--keep-work)      KEEP_WORK=1; shift ;;
		-h|--help)        usage; exit 0 ;;
		*)                die "未知参数：$1（用 --help 查看用法）" ;;
	esac
done

case "$INCLUDE_GATELY" in
	0|false|FALSE|no|NO|off|OFF) INCLUDE_GATELY=0 ;;
	*) INCLUDE_GATELY=1 ;;
esac
case "$ALLOW_REMOTE_PACKAGES" in
	1|true|TRUE|yes|YES|on|ON) ALLOW_REMOTE_PACKAGES=1 ;;
	*) ALLOW_REMOTE_PACKAGES=0 ;;
esac

mkdir -p "$LOG_DIR"
exec > >(tee -a "$LOG_FILE") 2>&1

log "仓库根目录：$ROOT_DIR"

# ---------------------------------------------------------------------------
# 0. 基础检查
# ---------------------------------------------------------------------------
[ -f "$CONFIG_SEED" ] || die "未找到编译配置：$CONFIG_SEED"

BASE_CMDS=(make gawk git zstd tar xz curl patch perl python3 rsync unzip file bc)
MISSING=()
for c in "${BASE_CMDS[@]}"; do
	command -v "$c" >/dev/null 2>&1 || MISSING+=("$c")
done
if [ "${#MISSING[@]}" -gt 0 ]; then
	warn "缺少命令：${MISSING[*]}"
	echo "Ubuntu/Debian 可执行："
	echo "  sudo apt-get update && sudo apt-get install -y \\"
	echo "    build-essential device-tree-compiler file gawk getopt git jq libncurses-dev \\"
	echo "    libssl-dev patch perl python3 python3-setuptools rsync unzip wget xz-utils zstd"
	die "请先补齐依赖"
fi

cfg_is() { grep -qE "^[[:space:]]*$1=y[[:space:]]*$" "$CONFIG_SEED"; }

# ---------------------------------------------------------------------------
# 1. 工具函数：GitHub 访问 / Gately 下载 / mihomo / SmartDNS UI
# ---------------------------------------------------------------------------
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
	url=$(git -C "$ROOT_DIR" remote get-url origin 2>/dev/null || true)
	case "$url" in
		https://github.com/*.git) printf '%s\n' "${url#https://github.com/}" | sed 's/\.git$//' ;;
		git@github.com:*.git)     printf '%s\n' "${url#git@github.com:}" | sed 's/\.git$//' ;;
		https://github.com/*)     printf '%s\n' "${url#https://github.com/}" | sed 's/\.git$//' ;;
		git@github.com:*)         printf '%s\n' "${url#git@github.com:}" | sed 's/\.git$//' ;;
		*) return 1 ;;
	esac
}

find_default_ib() {
	local c f
	for c in "$DIST_DIR" "$WRT_DIR/bin/targets/qualcommax/ipq807x"; do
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
	slug="$(repo_slug)" || die "无法从 git remote 解析仓库地址，请用 --ib 指定 ImageBuilder 压缩包"
	dest="$CACHE_DIR/ib-download"
	mkdir -p "$dest"

	if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
		if [ -n "$IB_RELEASE" ]; then
			tag="$IB_RELEASE"
		else
			while IFS= read -r t; do
				[ -n "$t" ] || continue
				if gh release view "$t" -R "$slug" --json assets --jq '.assets[].name' 2>/dev/null | grep -q 'imagebuilder'; then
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
		if [ -n "$IB_RELEASE" ]; then
			json=$(gh_api "https://api.github.com/repos/$slug/releases/tags/$IB_RELEASE") \
				|| die "无法访问 GitHub API（可设置 GITHUB_TOKEN）"
		else
			json=$(gh_api "https://api.github.com/repos/$slug/releases?per_page=30") \
				|| die "无法访问 GitHub API（可设置 GITHUB_TOKEN）"
		fi
		if command -v jq >/dev/null 2>&1; then
			if [ -n "$IB_RELEASE" ]; then
				url=$(printf '%s' "$json" | jq -r '.assets[]? | select(.name | test("imagebuilder")) | .browser_download_url' | head -n 1)
			else
				url=$(printf '%s' "$json" | jq -r '.[] | select(.assets | map(.name) | join(" ") | test("imagebuilder")) | .assets[] | select(.name | test("imagebuilder")) | .browser_download_url' | head -n 1)
			fi
		else
			url=$(printf '%s' "$json" | grep -oE 'https://github.com/[^"]+imagebuilder[^"]+' | head -n 1 || true)
		fi
		[ -n "$url" ] && [ "$url" != "null" ] || die "未在 Releases 中找到包含 imagebuilder 的版本，请先完成一次完整编译"
		log "从 GitHub Releases 下载 ImageBuilder：$url"
		curl -fSL --connect-timeout 30 --retry 3 -o "$dest/$(basename "$url")" "$url" \
			|| die "ImageBuilder 下载失败"
	fi

	ls -t "$dest"/*imagebuilder*.tar.zst 2>/dev/null | head -n 1
}

resolve_gately_tag() {
	if [ -n "$GATELY_TAG" ]; then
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

download_mihomo() {
	local cache="$CACHE_DIR/clash_meta"
	local dest="$CUSTOM_FILES/etc/openclash/core/clash_meta"
	mkdir -p "$(dirname "$dest")" "$CACHE_DIR"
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

resolve_smartdns_asset_url() {
	# 解析顺序与 Scripts/Settings.sh 保持一致：
	#   1) 匿名 API（60 次/小时）
	#   2) 有 GITHUB_TOKEN 时改用认证 API（5000 次/小时）
	#   3) 不访问 API：releases/latest 重定向 + 网页资产列表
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

download_smartdns_ui() {
	local so="$CUSTOM_FILES/usr/lib/smartdns/smartdns_ui.so"
	local www="$CUSTOM_FILES/usr/share/smartdns/wwwroot"
	local cache_so="$CACHE_DIR/smartdns_ui.so"
	local cache_www="$CACHE_DIR/smartdns-wwwroot"
	mkdir -p "$(dirname "$so")" "$CUSTOM_FILES/usr/share/smartdns" "$CACHE_DIR"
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
		warn "可 export GITHUB_TOKEN=<token> 后重试"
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

# ---------------------------------------------------------------------------
# 2. 定位并准备 ImageBuilder
# ---------------------------------------------------------------------------
if [ -n "$IB_DIR" ]; then
	[ -d "$IB_DIR" ] || die "指定的 ImageBuilder 目录不存在：$IB_DIR"
	IB="$(cd "$IB_DIR" && pwd)"
	[ -f "$IB/Makefile" ] || die "目录不是有效的 ImageBuilder（缺少 Makefile）：$IB"
	log "使用已解压的 ImageBuilder 目录：$IB"
elif [ -n "$IB_ARCHIVE" ]; then
	[ -f "$IB_ARCHIVE" ] || die "指定的 ImageBuilder 压缩包不存在：$IB_ARCHIVE"
	log "使用指定的 ImageBuilder 压缩包：$IB_ARCHIVE"
else
	if [ "$DOWNLOAD_IB" -eq 1 ]; then
		IB_ARCHIVE="$(download_ib_from_release)" || true
		[ -n "$IB_ARCHIVE" ] && [ -f "$IB_ARCHIVE" ] || die "ImageBuilder 下载失败"
	else
		IB_ARCHIVE="$(find_default_ib)" \
			|| die "未找到本地 ImageBuilder（dist/ 或 wrt/bin 下的 *imagebuilder*.tar.zst）。请先完成一次完整编译，或加 --download 从 Releases 下载。"
		log "自动选择本地最新 ImageBuilder：$IB_ARCHIVE"
	fi
fi

WORK_IB=""
if [ -z "${IB:-}" ]; then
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
	rm -rf "$IB/bin" "$IB/tmp"
fi

log "配置 ImageBuilder：关闭签名校验以安装未签名第三方包"
sed -i 's/^CONFIG_SIGNATURE_CHECK=y/# CONFIG_SIGNATURE_CHECK is not set/' "$IB/.config"

# 默认只用 ImageBuilder 自带的本地包（与完整编译同源，避免官方 snapshots 的新版本覆盖本地包或引入 kmod 不匹配）。
# 需要从官方源额外拉取未编译过的纯应用层包时，使用 --remote-packages / ALLOW_REMOTE_PACKAGES=1。
if [ "$ALLOW_REMOTE_PACKAGES" -eq 1 ]; then
	log "允许从官方 snapshots 拉取未编译的额外包（--remote-packages）"
	sed -i 's/^CONFIG_IB_STANDALONE=y/# CONFIG_IB_STANDALONE is not set/' "$IB/.config"
	cat > "$IB/repositories" <<'EOF'
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/base/packages.adb
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/luci/packages.adb
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/packages/packages.adb
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/routing/packages.adb
https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/telephony/packages.adb
EOF
else
	# 确保为独立本地模式（--ib-dir 复用时可能被上一次运行改过）
	if ! grep -q '^CONFIG_IB_STANDALONE=y$' "$IB/.config"; then
		sed -i 's/^# CONFIG_IB_STANDALONE is not set$/CONFIG_IB_STANDALONE=y/' "$IB/.config"
		grep -q '^CONFIG_IB_STANDALONE=y$' "$IB/.config" || echo 'CONFIG_IB_STANDALONE=y' >> "$IB/.config"
	fi
	rm -f "$IB/repositories"
fi

# ---------------------------------------------------------------------------
# 3. 准备本地包（Packages/ + Gately）
# ---------------------------------------------------------------------------
mkdir -p "$IB/packages"
# --ib-dir 复用时清掉上次残留的 Gately 包，避免多版本混入
rm -f "$IB"/packages/gately_*_openwrt_*.apk "$IB"/packages/luci-app-gately_*_openwrt_*.apk

if [ -d "$ROOT_DIR/Packages" ]; then
	log "合入仓库 Packages/ 目录下的预编译包"
	find "$ROOT_DIR/Packages" -type f \( -name "*.apk" -o -name "*.ipk" \) -exec cp -f {} "$IB/packages/" \;
fi

GATELY_PKGS=""
if [ "$INCLUDE_GATELY" -eq 1 ]; then
	log "准备 Gately 官方 OpenWrt 包（arm64 本体 + luci-app-gately）..."
	download_gately_assets "$IB/packages" || die "Gately 包下载/准备失败（可用 --no-gately 跳过）"
	# 注意：上游 apk 文件名不是 name-version.apk 格式，走目录索引按包名安装会报
	# “package mentioned in index not found”，这里直接以文件路径传给 PACKAGES
	GATELY_ARM64_APK=$(ls "$IB"/packages/gately_*_openwrt_arm64.apk 2>/dev/null | head -n 1 || true)
	GATELY_LUCI_APK=$(ls "$IB"/packages/luci-app-gately_*_openwrt_all.apk 2>/dev/null | head -n 1 || true)
	[ -n "$GATELY_ARM64_APK" ] && [ -n "$GATELY_LUCI_APK" ] || die "未找到已下载的 Gately apk 文件"
	GATELY_PKGS="./packages/$(basename "$GATELY_ARM64_APK") ./packages/$(basename "$GATELY_LUCI_APK")"
else
	log "已指定 --no-gately：跳过 Gately 集成"
fi

# ---------------------------------------------------------------------------
# 4. 准备 custom_files（Files/ + mihomo + SmartDNS UI + LAN 默认配置）
# ---------------------------------------------------------------------------
CUSTOM_FILES="$IB/custom_files"
rm -rf "$CUSTOM_FILES"
mkdir -p "$CUSTOM_FILES/etc/uci-defaults" "$CUSTOM_FILES/etc/openclash/core" \
	"$CUSTOM_FILES/usr/lib/smartdns" "$CUSTOM_FILES/usr/share/smartdns"

if [ -d "$ROOT_DIR/Files" ]; then
	log "注入 Files/ 预置覆盖文件"
	cp -rf "$ROOT_DIR/Files/." "$CUSTOM_FILES/"
	chmod +x "$CUSTOM_FILES"/usr/sbin/* "$CUSTOM_FILES"/etc/init.d/* "$CUSTOM_FILES"/etc/uci-defaults/* 2>/dev/null || true
fi

if cfg_is CONFIG_PACKAGE_luci-app-openclash && ! cfg_is CONFIG_LUCI_APP_OPENCLASH_INCLUDE_CORE; then
	download_mihomo
else
	log "未启用内置 mihomo 内核（或已使用 INCLUDE_CORE），跳过 mihomo 下载"
fi

if cfg_is CONFIG_PACKAGE_luci-app-smartdns || cfg_is CONFIG_PACKAGE_smartdns; then
	download_smartdns_ui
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
# 5. 解析包列表并执行重打包
# ---------------------------------------------------------------------------
log "解析包列表：$CONFIG_SEED"
PKG_ADD=$(sed -n 's/^CONFIG_PACKAGE_\([^=]*\)=y$/\1/p' "$CONFIG_SEED" | grep -v '^dnsmasq_full_' | tr '\n' ' ')
PKG_DEL=$(sed -n 's/^# CONFIG_PACKAGE_\([^ ]*\) is not set$/-\1/p; s/^CONFIG_PACKAGE_\([^=]*\)=n$/-\1/p' "$CONFIG_SEED" | tr '\n' ' ')

# 过滤掉当前 ImageBuilder 本地不存在的包（例如 Config 中已过时/改名的条目，或尚未完整编译的
# kmod-wireguard），避免 apk 解析世界时直接整体失败。
FILTERED_PKG_ADD=""
for p in $PKG_ADD; do
	if ls "$IB"/packages/"$p"-*.apk >/dev/null 2>&1; then
		FILTERED_PKG_ADD="$FILTERED_PKG_ADD $p"
	else
		warn "包 $p 不在当前 ImageBuilder 中（源码可能已更名/移除，或完整编译底座尚未包含它），本次已临时剔除"
	fi
done
PKG_ADD="$FILTERED_PKG_ADD"

FINAL_PKGS="$PKG_ADD $PKG_DEL $GATELY_PKGS $EXTRA_PACKAGES"
log "最终包列表：$FINAL_PKGS"

log "开始极速重打包（make image PROFILE=xiaomi_ax9000-stock）..."
mkdir -p "$IB/tmp"
(
	cd "$IB"
	make image PROFILE="xiaomi_ax9000-stock" PACKAGES="$FINAL_PKGS" FILES="./custom_files"
)

# ---------------------------------------------------------------------------
# 6. 收集产物到 dist/（不删除 dist 中已有的 ImageBuilder 等其它文件）
# ---------------------------------------------------------------------------
OUT_DIR="$IB/bin/targets/qualcommax/ipq807x"
[ -d "$OUT_DIR" ] || die "未找到打包产物目录：$OUT_DIR"
mkdir -p "$DIST_DIR"

COPIED=0
while IFS= read -r f; do
	[ -n "$f" ] || continue
	cp -f "$f" "$DIST_DIR/" && COPIED=$((COPIED + 1))
done < <(find "$OUT_DIR" -maxdepth 1 -type f \( -name '*ax9000*' -o -name 'sha256sums' \) 2>/dev/null)

if [ "$COPIED" -gt 0 ]; then
	log "已复制 $COPIED 个重打包产物到：$DIST_DIR"
	find "$DIST_DIR" -maxdepth 1 -type f \( -name '*ax9000*' -o -name 'sha256sums' \) \
		-printf '%TY-%Tm-%Td %TH:%TM  %10s  %f\n' | sort -r | head -20
else
	warn "未在 $OUT_DIR 找到重打包产物，请检查上方输出"
fi
log "重打包日志：$LOG_FILE"
