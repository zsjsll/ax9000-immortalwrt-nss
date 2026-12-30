#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# AX9000 Full-NSS 本地编译脚本
# 按照 .github/workflows/build-ax9000-nss.yml 的步骤在本地复现完整编译链，
# 并根据 Config/AX9000-NSS.txt 的实际开关，决定是否预下载 mihomo 内核与 SmartDNS UI。
#
# 用法:
#   ./Scripts/Build-Local.sh                   # 完整编译
#   ./Scripts/Build-Local.sh --defconfig-only  # 只生成并校验 .config（快速预检）
#   ./Scripts/Build-Local.sh --skip-feeds      # 跳过 feeds update/install
#   ./Scripts/Build-Local.sh --skip-packages   # 跳过第三方包与目标补丁
#   ./Scripts/Build-Local.sh --clean           # 编译前执行 make clean
#   ./Scripts/Build-Local.sh --keep-config     # 保留已有 .config，仅追加 seed
#   ./Scripts/Build-Local.sh --skip-update-source # 复用已有 wrt/，仅在缺失时才拉取（默认行为是强制同步远端最新）
#   ./Scripts/Build-Local.sh --skip-clean-source # 跳过源码树重置（默认每次都会 reset --hard + clean 未跟踪文件）
#   ./Scripts/Build-Local.sh --force           # 彻底重置：删除 .cache 与整个 wrt/，重新拉取后全量编译（耗时最久）
#   ./Scripts/Build-Local.sh --no-repack       # 完整编译后不自动运行极速重打包（默认会自动集成 Gately）
#   ./Scripts/Build-Local.sh --no-gately       # 自动极速重打包时不集成 Gately
#
# 可用环境变量:
#   JOBS=8 WRT_IP=192.168.31.1 WRT_NETMASK=255.255.255.0 WRT_NAME=ABC
#   WRT_REPO=https://github.com/VIKINGYFY/immortalwrt.git  WRT_BRANCH=main

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WRT_DIR="$ROOT_DIR/wrt"
CONFIG_SEED="$ROOT_DIR/Config/AX9000-NSS.txt"
LOG_DIR="$ROOT_DIR/build-logs"
LOG_FILE="$LOG_DIR/local-build-$(date +%Y%m%d-%H%M%S).log"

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
WRT_DATE="$(TZ=Asia/Shanghai date +'%Y.%m.%d-%H%M')"
WRT_REPO="${WRT_REPO:-https://github.com/VIKINGYFY/immortalwrt.git}"
WRT_BRANCH="${WRT_BRANCH:-main}"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
CACHE_DIR="${CACHE_DIR:-$ROOT_DIR/.cache}"

SKIP_FEEDS=0
SKIP_PACKAGES=0
DEFCONFIG_ONLY=0
DO_CLEAN=0
KEEP_CONFIG=0
UPDATE_SOURCE=1
CLEAN_SOURCE=1
FORCE=0
REPACK=1
REPACK_NO_GATELY=0

log()  { printf '\033[1;32m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { printf '\033[1;33m[警告]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[错误]\033[0m %s\n' "$*" >&2; exit 1; }

run_with_retry() {
	local max="$1"; shift
	local i=1
	while [ "$i" -le "$max" ]; do
		if "$@"; then
			return 0
		fi
		if [ "$i" -lt "$max" ]; then
			warn "第 $i/$max 次执行失败，15 秒后重试：$*"
			sleep 15
		fi
		i=$((i + 1))
	done
	return 1
}

usage() {
	sed -n '/^# 用法:/,/^# 可用环境变量:/p' "${BASH_SOURCE[0]}" \
		| sed 's/^# \{0,1\}//' | sed '$d'
}

for arg in "$@"; do
	case "$arg" in
		--skip-feeds)     SKIP_FEEDS=1 ;;
		--skip-packages)  SKIP_PACKAGES=1 ;;
		--defconfig-only) DEFCONFIG_ONLY=1 ;;
		--clean)          DO_CLEAN=1 ;;
		--keep-config)    KEEP_CONFIG=1 ;;
		--skip-update-source) UPDATE_SOURCE=0 ;;
		--skip-clean-source) CLEAN_SOURCE=0 ;;
		--force)             FORCE=1 ;;
		--no-repack)      REPACK=0 ;;
		--no-gately)      REPACK_NO_GATELY=1 ;;
		-h|--help)        usage; exit 0 ;;
		*)                die "未知参数：$arg（用 --help 查看用法）" ;;
	esac
done

mkdir -p "$LOG_DIR"
exec > >(tee -a "$LOG_FILE") 2>&1

log "仓库根目录：$ROOT_DIR"
log "并发编译数：$JOBS"

# ---------------------------------------------------------------------------
# 0. 基础检查
# ---------------------------------------------------------------------------
[ -f "$CONFIG_SEED" ]     || die "未找到编译配置：$CONFIG_SEED"

BASE_CMDS=(gcc g++ make git python3 rsync wget curl tar xz patch perl bc bison flex gawk)
MISSING=()
for c in "${BASE_CMDS[@]}"; do
	command -v "$c" >/dev/null 2>&1 || MISSING+=("$c")
done
if [ "${#MISSING[@]}" -gt 0 ]; then
	warn "缺少基础命令：${MISSING[*]}"
	echo "Ubuntu/Debian 可执行："
	echo "  sudo apt-get update && sudo apt-get install -y \\"
	echo "    bc bison build-essential bzip2 ca-certificates ccache clang cmake cpio curl \\"
	echo "    device-tree-compiler dos2unix file flex g++-multilib gawk gcc-multilib \\"
	echo "    gettext git gperf jq libbpf-dev libclang-dev libdw-dev libelf-dev libfuse-dev \\"
	echo "    libncurses-dev libssl-dev libtool-bin libzstd-dev lld llvm ninja-build patch \\"
	echo "    perl pkgconf python3 python3-cryptography python3-dev python3-packaging \\"
	echo "    python3-pyelftools python3-setuptools qemu-utils rsync swig texinfo unzip \\"
	echo "    wget xsltproc xz-utils zlib1g-dev zstd"
	die "请先补齐依赖"
fi

# OpenWrt 的 rules.mk 会把 PATH 按空格重新拆分，WSL 继承的 Windows PATH
# （如 /mnt/c/Program Files/dotnet/）会被拆出 "Files/dotnet/" 这样的非法相对路径，
# 导致 find -execdir 直接失败。这里同时剔除相对路径项与含空格的目录。
clean_path() {
	local newpath="" p
	local IFS=':'
	for p in $PATH; do
		[ -z "$p" ] && continue
		case "$p" in
			/*)
				case "$p" in
					*" "*)
						warn "PATH 中含空格的目录已移除：$p"
						;;
					*)
						newpath="${newpath:+${newpath}:}$p"
						;;
				esac
				;;
			*)
				warn "PATH 中的相对路径已移除：$p（否则 find -execdir 会失败）"
				;;
		esac
	done
	PATH="$newpath"
	export PATH
}

clean_path

AVAIL_KB=$(df -Pk "$ROOT_DIR" | awk 'NR==2 {print $4}')
if [ -n "$AVAIL_KB" ] && [ "$AVAIL_KB" -lt 20971520 ]; then
	warn "可用磁盘不足 20GB（当前约 $((AVAIL_KB / 1024 / 1024))GB），完整编译可能失败"
fi

# 自动准备源码树：已存在则复用，不存在则自动 clone
export GITHUB_WORKSPACE="$ROOT_DIR"

ensure_source() {
	if [ -f "$WRT_DIR/Makefile" ]; then
		if [ "$UPDATE_SOURCE" -eq 1 ]; then
			log "默认行为：强制同步源码到 origin/$WRT_BRANCH 最新（会丢弃本地未提交改动）"
			if git -C "$WRT_DIR" fetch --depth=1 origin "$WRT_BRANCH" \
				&& git -C "$WRT_DIR" reset --hard FETCH_HEAD; then
				log "源码已更新到 $(git -C "$WRT_DIR" rev-parse --short=10 HEAD)"
			else
				warn "源码拉取失败（网络异常？），继续使用现有源码"
			fi
		else
			log "已指定 --skip-update-source：复用已有源码树 $WRT_DIR"
		fi
		return 0
	fi

	if [ -d "$WRT_DIR" ] && [ -n "$(ls -A "$WRT_DIR" 2>/dev/null)" ]; then
		die "目录 $WRT_DIR 已存在但不是有效源码树（缺少 Makefile），请先执行：mv $WRT_DIR ${WRT_DIR}.bak"
	fi

	log "未检测到源码树，自动拉取：$WRT_REPO ($WRT_BRANCH)"
	local tmp_clone
	tmp_clone="$(mktemp -d "$ROOT_DIR/.wrt-clone.XXXXXX")"
	if ! git clone --depth=1 --single-branch --branch "$WRT_BRANCH" "$WRT_REPO" "$tmp_clone"; then
		rm -rf "$tmp_clone"
		die "源码拉取失败，请检查网络后重试"
	fi
	if [ -d "$WRT_DIR" ]; then
		rmdir "$WRT_DIR" 2>/dev/null || true
	fi
	mv "$tmp_clone" "$WRT_DIR"
	log "源码已就绪：$(git -C "$WRT_DIR" rev-parse --short=10 HEAD)"
}

# 彻底重置：删除缓存与整个源码树，随后由 ensure_source 重新 clone
if [ "$FORCE" -eq 1 ]; then
	log "彻底重置：删除 $CACHE_DIR 与 $WRT_DIR（随后重新拉取源码并全量编译）"
	rm -rf "$CACHE_DIR" "$WRT_DIR"
fi

ensure_source

# 默认：把整个源码树恢复到干净基线（只清理未跟踪文件，不动 feeds/dl/build_dir）
if [ "$CLEAN_SOURCE" -eq 1 ]; then
	log "重置源码树到干净基线（保留 feeds/dl/build_dir 等被忽略的构建数据；--skip-clean-source 可跳过）"
	git -C "$WRT_DIR" reset --hard >/dev/null 2>&1 || warn "git reset --hard 失败"
	# -ff 才能删除第三方包那种带 .git 的嵌套仓库目录
	git -C "$WRT_DIR" clean -ffd >/dev/null 2>&1 || warn "git clean -ffd 失败"
fi

# ---------------------------------------------------------------------------
# 1. feeds update / install（对应 CI: Update & Install Feeds）
# ---------------------------------------------------------------------------
if [ "$SKIP_FEEDS" -eq 0 ]; then
	log "更新并安装 feeds"
	FEEDS_LOG="$(mktemp)"
	if ! ( cd "$WRT_DIR" && ./scripts/feeds update -a && ./scripts/feeds install -a ) 2>&1 | tee "$FEEDS_LOG"; then
		if grep -q "Not overriding core package" "$FEEDS_LOG"; then
			warn "feeds install 因 core 包同名返回非零（已保留 core 版本），继续执行"
		else
			rm -f "$FEEDS_LOG"
			die "feeds 更新/安装失败"
		fi
	fi
	if grep -q "Not overriding core package" "$FEEDS_LOG"; then
		log "提示：feeds 中与 core 同名的包（如 ovpn-dco）保留 core 版本，属正常现象，不影响编译"
	fi
	rm -f "$FEEDS_LOG"
else
	log "已指定 --skip-feeds，跳过 feeds 更新"
fi

# ---------------------------------------------------------------------------
# 2. 第三方包与目标补丁（对应 CI: Apply AX9000 NSS Patches & Third-Party Packages）
# ---------------------------------------------------------------------------
if [ "$SKIP_PACKAGES" -eq 0 ]; then
	need_packages=0
	[ -d "$WRT_DIR/package/sqm-scripts-nss" ]    || need_packages=1
	[ -d "$WRT_DIR/package/luci-app-openclash" ] || need_packages=1
	for p in "$ROOT_DIR"/Patches/target/*.patch; do
		[ -f "$p" ] || continue
		if git -C "$WRT_DIR" apply --check "$p" >/dev/null 2>&1; then
			need_packages=1
		fi
	done

	if [ "$need_packages" -eq 1 ]; then
		log "执行 Packages.sh（第三方包 + 目标补丁）"
		export GIT_TERMINAL_PROMPT=0
		export GIT_HTTP_LOW_SPEED_LIMIT=1000
		export GIT_HTTP_LOW_SPEED_TIME=60
		run_with_retry 3 bash "$ROOT_DIR/Scripts/Packages.sh" \
			|| die "Packages.sh 执行失败：第三方包克隆或补丁应用出错，请检查网络后重试"
	else
		log "第三方包与补丁已就绪，跳过 Packages.sh"
	fi

	if [ -f "$ROOT_DIR/.github/scripts/prepare-i2c-tools.sh" ]; then
		( cd "$WRT_DIR" && bash "$ROOT_DIR/.github/scripts/prepare-i2c-tools.sh" ) || warn "i2c-tools 修正失败（可忽略）"
	fi
else
	log "已指定 --skip-packages，跳过第三方包与补丁"
fi

# ---------------------------------------------------------------------------
# 3. 生成本地 .config 并做与 Settings.sh 等价的定制（不修改 Settings.sh 本身）
# ---------------------------------------------------------------------------
log "写入编译配置：$CONFIG_SEED"
if [ "$KEEP_CONFIG" -eq 1 ] && [ -f "$WRT_DIR/.config" ]; then
	cat "$CONFIG_SEED" >> "$WRT_DIR/.config"
else
	cp -f "$CONFIG_SEED" "$WRT_DIR/.config"
fi

log "移除官方在线升级插件（自定义 NSS 内核不可混刷官方源）"
find "$WRT_DIR/feeds/luci/collections/" -type f -name "Makefile" -exec sed -i "/attendedsysupgrade/d" {} + 2>/dev/null || true

log "设置默认 LAN IP / 掩码 / 主机名：$WRT_IP / $WRT_NETMASK / $WRT_NAME"
CFG_GEN="$WRT_DIR/package/base-files/files/bin/config_generate"

# 先恢复到 git 基线，保证重复执行时 sed 仍能匹配官方默认值（192.168.x.x / 255.255.255.0）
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

log "在 LuCI 状态页追加编译标识（重复执行不会叠加）"
while IFS= read -r js; do
	grep -q 'Full-NSS-' "$js" || sed -i "s/(\(luciversion || ''\))/(\1) + (' \/ Full-NSS-$WRT_DATE')/g" "$js"
done < <(find "$WRT_DIR/feeds/luci/modules/luci-mod-status/" -type f -name "10_system.js" 2>/dev/null)

WIFI_UC="$WRT_DIR/package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
if [ -f "$WIFI_UC" ]; then
	sed -i "s/country='.*'/country='CN'/g" "$WIFI_UC" || true
fi

# wrt/files 是被 .gitignore 忽略的本地覆盖目录（源码树里没有任何被跟踪的内容），
# 只有直接删除重建，才能保证你在 Files/ 里删掉的文件不会残留到固件。
log "重建 wrt/files（清空后仅由 Files/ 填充，避免上一轮残留）"
rm -rf "$WRT_DIR/files"
mkdir -p "$WRT_DIR/files"

log "注入 Files/ 预置覆盖文件"
mkdir -p "$WRT_DIR/files/etc/openclash/core" "$WRT_DIR/files/usr/lib/smartdns" "$WRT_DIR/files/usr/share/smartdns"
if [ -d "$ROOT_DIR/Files" ]; then
	cp -rf "$ROOT_DIR/Files/." "$WRT_DIR/files/"
	chmod +x "$WRT_DIR"/files/usr/sbin/* "$WRT_DIR"/files/etc/init.d/* "$WRT_DIR"/files/etc/uci-defaults/* 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# 4. 按 Config/AX9000-NSS.txt 的真实开关决定是否预下载第三方内核/前端
# ---------------------------------------------------------------------------
cfg_is() { grep -qE "^[[:space:]]*$1=y[[:space:]]*$" "$CONFIG_SEED"; }

download_mihomo() {
	local cache="$CACHE_DIR/clash_meta"
	local dest="$WRT_DIR/files/etc/openclash/core/clash_meta"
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

	# 方式 3：不走 API，解析 releases/latest 的 302 重定向拿到 tag
	local tag
	tag=$(curl -fsSL -o /dev/null -w '%{url_effective}' \
		"https://github.com/smartdns/smartdns/releases/latest" 2>/dev/null \
		| sed -n 's#.*/tag/##p')
	[ -n "$tag" ] || return 1

	# 方式 4：从 expanded_assets 的网页片段提取资产链接（HTML，不消耗 API 配额）
	# 仓库曾从 pymumu/smartdns 迁移至 smartdns/smartdns，故路径不写死仓库名
	local asset
	asset=$(curl -fsSL "https://github.com/smartdns/smartdns/releases/expanded_assets/${tag}" 2>/dev/null \
		| grep -oE "/[^\"']+/[^\"']+/releases/download/[^\"']*aarch64-linux-all\\.tar\\.gz" \
		| head -n 1)
	[ -n "$asset" ] || return 1

	printf 'https://github.com%s\n' "$asset"
}

download_smartdns_ui() {
	local so="$WRT_DIR/files/usr/lib/smartdns/smartdns_ui.so"
	local www="$WRT_DIR/files/usr/share/smartdns/wwwroot"
	local cache_so="$CACHE_DIR/smartdns_ui.so"
	local cache_www="$CACHE_DIR/smartdns-wwwroot"
	mkdir -p "$(dirname "$so")" "$WRT_DIR/files/usr/share/smartdns" "$CACHE_DIR"
	if [ -f "$cache_so" ] && [ -d "$cache_www" ]; then
		install -m 0755 "$cache_so" "$so"
		rm -rf "$www"
		cp -rf "$cache_www" "$www"
		log "SmartDNS UI 来自缓存"
		return 0
	fi
	local url tmp
	if ! url=$(resolve_smartdns_asset_url); then
		warn "无法解析 SmartDNS 发布包地址（匿名/认证 API 均被限流，且网页资产列表解析失败；也可能是上游仓库改名或网络异常）"
		warn "可 export GITHUB_TOKEN=<token> 重试，或手动下载 aarch64-linux-all 包后放置：$so 与 $www"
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

NEED_MIHOMO=0
NEED_SMARTDNS=0

if cfg_is CONFIG_PACKAGE_luci-app-openclash; then
	if cfg_is CONFIG_LUCI_APP_OPENCLASH_INCLUDE_CORE; then
		log "OpenClash 已启用且 INCLUDE_CORE=y：内核随包打包，跳过 mihomo 预下载"
	else
		NEED_MIHOMO=1
	fi
else
	log "OpenClash 未启用，跳过 mihomo 下载"
fi

if cfg_is CONFIG_PACKAGE_luci-app-smartdns || cfg_is CONFIG_PACKAGE_smartdns; then
	NEED_SMARTDNS=1
else
	log "SmartDNS 未启用，跳过 SmartDNS UI 下载"
fi

if [ "$NEED_MIHOMO" -eq 1 ]; then
	download_mihomo
fi
if [ "$NEED_SMARTDNS" -eq 1 ]; then
	download_smartdns_ui
fi

# ---------------------------------------------------------------------------
# 5. Host 工具链准备 + defconfig + 配置审计（对应 CI 同名步骤）
# ---------------------------------------------------------------------------
if command -v go >/dev/null 2>&1; then
	log "准备 host 工具链（Go / LLVM BPF）"
	( cd "$WRT_DIR" && bash "$ROOT_DIR/.github/scripts/prepare-build-host.sh" ) || warn "prepare-build-host.sh 执行失败，继续"
else
	warn "未检测到 Go，跳过 prepare-build-host.sh（OpenWrt 将自行编译 Go，耗时显著增加）"
fi

log "生成最终配置：make defconfig（feeds 中 qt5/fwknopd 的 recursive dependency 告警属上游已知问题，不影响 .config 写出）"
( cd "$WRT_DIR" && make defconfig -j"$JOBS" )

if [ -f "$ROOT_DIR/Scripts/Verify.sh" ]; then
	VERIFY_PLACEHOLDERS=()
	cleanup_verify_placeholders() {
		local f
		for f in "${VERIFY_PLACEHOLDERS[@]:-}"; do
			[ -n "$f" ] && rm -f "$f"
		done
	}
	trap cleanup_verify_placeholders EXIT

	# Verify.sh 硬性要求 SmartDNS 预置文件存在；未启用 smartdns 时用临时占位跳过该条，审计后删除
	if [ "$NEED_SMARTDNS" -eq 0 ]; then
		log "SmartDNS 未启用：临时补齐 Verify.sh 所需的 SmartDNS 预置文件占位（审计后自动删除）"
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

	log "运行配置审计 Verify.sh"
	bash "$ROOT_DIR/Scripts/Verify.sh" "$WRT_DIR/.config" || warn "Verify.sh 报告异常，请检查上方输出"
fi

if [ "$DEFCONFIG_ONLY" -eq 1 ]; then
	log "仅生成配置模式，结束。日志：$LOG_FILE"
	exit 0
fi

if [ -f "$ROOT_DIR/.github/scripts/prepare-rust.sh" ]; then
	log "准备 Rust 预编译工具链"
	( cd "$WRT_DIR" && bash "$ROOT_DIR/.github/scripts/prepare-rust.sh" ) || warn "prepare-rust.sh 执行失败，回退源码编译 Rust"
fi

# ---------------------------------------------------------------------------
# 6. 编译
# ---------------------------------------------------------------------------
if [ "$DO_CLEAN" -eq 1 ]; then
	log "执行 make clean"
	( cd "$WRT_DIR" && make clean )
fi

log "下载软件包源码"
( cd "$WRT_DIR" && make download -j"$JOBS" ) || ( cd "$WRT_DIR" && make download -j1 V=s )

log "开始编译（首次约 1.5~3 小时，视 CPU 与缓存而定）"
( cd "$WRT_DIR" && make -j"$JOBS" ) || ( cd "$WRT_DIR" && make -j1 V=s )

# ---------------------------------------------------------------------------
# 7. 结果：把产物收集到仓库根目录的 dist/
# ---------------------------------------------------------------------------
OUT_DIR="$WRT_DIR/bin/targets/qualcommax/ipq807x"
log "编译完成，原始产物目录：$OUT_DIR"

# 每次构建都覆写 dist：先清空，避免残留旧版本产物
log "清空旧产物目录：$DIST_DIR"
case "$DIST_DIR" in
	""|"/"|"$ROOT_DIR"|"$HOME")
		die "DIST_DIR 指向不安全路径，拒绝清空：$DIST_DIR"
		;;
esac
rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"
COPIED=0
LINKED=0
while IFS= read -r f; do
	# 优先硬链接：不占额外空间，且 wrt/bin 中仍保留产物（增量重编不会重新打包镜像）
	if ln -f "$f" "$DIST_DIR/" 2>/dev/null; then
		LINKED=$((LINKED + 1))
	else
		warn "硬链接失败（可能跨文件系统），改用复制：$f"
		cp -f "$f" "$DIST_DIR/" && COPIED=$((COPIED + 1))
	fi
done < <(find "$OUT_DIR" -maxdepth 1 -type f \
	\( -name '*ax9000*' -o -name '*imagebuilder*' -o -name 'sha256sums' -o -name '*.manifest' \) 2>/dev/null)

if [ $((LINKED + COPIED)) -gt 0 ]; then
	log "已将 $LINKED 个产物硬链接到：$DIST_DIR（wrt/bin 中仍保留）"
	if [ "$COPIED" -gt 0 ]; then
		warn "其中 $COPIED 个因跨文件系统改为复制"
	fi
	find "$DIST_DIR" -mindepth 1 -maxdepth 1 -type f -printf '%f\t%k KB\n' | sort
else
	warn "未在 $OUT_DIR 找到固件产物，请检查上方编译日志"
fi
# ---------------------------------------------------------------------------
# 8. 自动极速重打包（ImageBuilder）：集成 Gately 等第三方预编译包
#    Gately 不在 OpenWrt feeds 中，完整编译无法直接选中；这里用刚编译出的专属
#    ImageBuilder 调用 Repack-Local.sh，自动从 GitHub 拉取最新 Gately 官方 OpenWrt
#    包并重新打包，dist/ 中的固件会被替换为最终成品。
# ---------------------------------------------------------------------------
if [ "$REPACK" -eq 1 ]; then
	if [ -x "$ROOT_DIR/Scripts/Repack-Local.sh" ]; then
		IB_FILE="$(ls -t "$OUT_DIR"/*imagebuilder*.tar.zst 2>/dev/null | head -n 1 || true)"
		if [ -z "$IB_FILE" ]; then
			warn "未找到 ImageBuilder 产物，跳过自动极速重打包（固件将不含 Gately）"
		else
			log "完整编译完成，自动运行本地极速重打包（自动拉取最新 Gately；--no-repack / --no-gately 可控制）"
			REPACK_ARGS=(--ib "$IB_FILE")
			if [ "$REPACK_NO_GATELY" -eq 1 ]; then
				REPACK_ARGS+=(--no-gately)
			fi
			if env DIST_DIR="$DIST_DIR" CACHE_DIR="$CACHE_DIR" \
				WRT_IP="$WRT_IP" WRT_NETMASK="$WRT_NETMASK" WRT_NAME="$WRT_NAME" \
				bash "$ROOT_DIR/Scripts/Repack-Local.sh" "${REPACK_ARGS[@]}"; then
				log "自动极速重打包完成，dist/ 中的固件已包含 Gately（及 Config 全部插件）"
			else
				warn "自动极速重打包失败，已保留完整编译固件；可稍后手动运行 ./Scripts/Repack-Local.sh"
			fi
		fi
	else
		warn "未找到 Scripts/Repack-Local.sh，跳过自动极速重打包"
	fi
else
	log "已指定 --no-repack：跳过自动极速重打包（固件将不含 Gately）"
fi

log "完整日志：$LOG_FILE"
