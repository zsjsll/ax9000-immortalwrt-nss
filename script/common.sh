#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# AX9000 构建脚本公共库（被入口脚本与 steps/ 子脚本 source）。
# 提供：路径解析、.env 加载、日志函数、状态文件、桌面检测、产物目录解析。
#
# 约定：所有 steps 通过环境变量通信（见 README / plan）：
#   读：WRT_DIR JOBS WRT_IP WRT_NETMASK WRT_NAME WRT_REPO WRT_BRANCH
#       WRT_EXTRA_PACKAGES WRT_TEST CACHE_DIR LOG_DIR OUT_DIR INCLUDE_GATELY
#       INCLUDE_MOMO INCLUDE_HONK ALLOW_REMOTE_PACKAGES EXTRA_PACKAGES
#       GATELY_TAG MOMO_TAG
#       STRIP_CN_MIRRORS
#       IB_ARCHIVE IB_DIR IB_RELEASE DOWNLOAD_IB KEEP_WORK
#   写（状态文件）：WRT_DATE WRT_HASH WRT_BRANCH WRT_KVER WRT_LUCI_LIST
#                   NEED_SMARTDNS FINAL_PKGS

# ---------------------------------------------------------------------------
# 路径与基础变量
# ---------------------------------------------------------------------------
# AX9000_ROOT：仓库根目录。steps 被单独调用时自动向上探测（含 script/ 两层）。
if [ -z "${AX9000_ROOT:-}" ]; then
	_self="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
	case "$_self" in
		*/script/steps) AX9000_ROOT="$(cd -- "$_self/../.." && pwd)" ;;
		*/script)       AX9000_ROOT="$(cd -- "$_self/.." && pwd)" ;;
		*)              AX9000_ROOT="$_self" ;;
	esac
	unset _self
fi
export AX9000_ROOT

# GITHUB_WORKSPACE 兼容：CI 环境沿用 GitHub 变量，本地统一用 AX9000_ROOT
export GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$AX9000_ROOT}"

CONFIG_SEED="$AX9000_ROOT/Config/AX9000-NSS.txt"
WRT_DIR="${WRT_DIR:-$AX9000_ROOT/wrt}"
CACHE_DIR="${CACHE_DIR:-$AX9000_ROOT/.cache}"
LOG_DIR="${LOG_DIR:-$AX9000_ROOT/logs}"
AX9000_STATE_FILE="${AX9000_STATE_FILE:-$CACHE_DIR/build-state.env}"

# 构建参数默认值
JOBS="${JOBS:-$(nproc)}"
WRT_IP="${WRT_IP:-192.168.31.1}"
WRT_NETMASK="${WRT_NETMASK:-255.255.255.0}"
WRT_NAME="${WRT_NAME:-ABC}"
WRT_REPO="${WRT_REPO:-https://github.com/VIKINGYFY/immortalwrt.git}"
WRT_BRANCH="${WRT_BRANCH:-main}"
WRT_EXTRA_PACKAGES="${WRT_EXTRA_PACKAGES:-}"

# ---------------------------------------------------------------------------
# .env 加载（可选；已存在的环境变量优先，.env 不会覆盖它们）
# ---------------------------------------------------------------------------
load_env_file() {
	local env_file="${ENV_FILE:-$AX9000_ROOT/.env}"
	[ -f "$env_file" ] || return 0
	printf '\033[1;32m[%s]\033[0m 加载环境变量文件：%s\n' "$(date +%H:%M:%S)" "$env_file"
	local line key val
	while IFS= read -r line || [ -n "$line" ]; do
		line="${line%$'\r'}"
		case "$line" in
			''|'#'*) continue ;;
		esac
		line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/^export[[:space:]]\+//')"
		key="${line%%=*}"
		[ "$key" != "$line" ] || continue
		key="$(printf '%s' "$key" | tr -d '[:space:]')"
		[ -n "$key" ] || continue
		# 已存在的环境变量优先（含调用方显式传入的值）
		[ -z "${!key:-}" ] || continue
		val="${line#*=}"
		val="${val#\"}"; val="${val%\"}"
		val="${val#\'}"; val="${val%\'}"
		export "$key=$val"
	done < "$env_file"
}

# ---------------------------------------------------------------------------
# 日志函数
# ---------------------------------------------------------------------------
log()  { printf '\033[1;32m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { printf '\033[1;33m[警告]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[错误]\033[0m %s\n' "$*" >&2; exit 1; }

# 带重试的执行（网络操作常用）：run_with_retry <次数> <命令...>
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

# ---------------------------------------------------------------------------
# 状态文件：steps 之间传递 WRT_DATE / WRT_HASH 等运行期变量
# ---------------------------------------------------------------------------
state_set() {
	# state_set KEY VALUE —— 追加/覆盖写入状态文件并导出到当前 shell
	local key="$1" val="$2"
	mkdir -p "$(dirname "$AX9000_STATE_FILE")"
	# 先移除同名旧条目（覆盖语义），再追加
	if [ -f "$AX9000_STATE_FILE" ]; then
		local tmp; tmp="$(mktemp)"
		grep -v "^${key}=" "$AX9000_STATE_FILE" > "$tmp" || true
		mv "$tmp" "$AX9000_STATE_FILE"
	fi
	printf '%s=%s\n' "$key" "$val" >> "$AX9000_STATE_FILE"
	export "$key=$val"
}

state_load() {
	# 把状态文件全部键值导出到当前 shell（入口脚本在调用 steps 前执行一次）
	[ -f "$AX9000_STATE_FILE" ] || return 0
	local line key
	while IFS= read -r line; do
		[ -n "$line" ] || continue
		key="${line%%=*}"
		[ -n "$key" ] || continue
		export "$key=${line#*=}"
	done < "$AX9000_STATE_FILE"
}

state_get() {
	# state_get KEY —— 从状态文件读单个值（找不到输出空）
	local key="$1"
	[ -f "$AX9000_STATE_FILE" ] || return 0
	sed -n "s/^${key}=//p" "$AX9000_STATE_FILE" | tail -n 1
}

# ---------------------------------------------------------------------------
# 配置开关判断：cfg_is CONFIG_xxx —— 检查 Config/AX9000-NSS.txt 中 =y 的项
# ---------------------------------------------------------------------------
cfg_is() { grep -qE "^[[:space:]]*$1=y[[:space:]]*$" "$CONFIG_SEED"; }

# ---------------------------------------------------------------------------
# 步骤脚本统一初始化：加载 .env + 建目录 + 本步骤日志落盘到 logs/
#   每个 steps/XX_*.sh 顶部调用 step_init；STEP_LOG_NAME 可覆盖日志名前缀。
# ---------------------------------------------------------------------------
step_init() {
	load_env_file
	mkdir -p "$LOG_DIR" "$CACHE_DIR"
	local name="${STEP_LOG_NAME:-}"
	# 未指定时自动取调用者脚本名（如 07_defconfig.sh → 07_defconfig）
	[ -n "$name" ] || name="$(basename "${BASH_SOURCE[1]:-step}" .sh)"
	local logfile
	logfile="$LOG_DIR/${name}-$(date +%Y%m%d-%H%M%S).log"
	exec > >(tee -a "$logfile") 2>&1
	export STEP_LOG_FILE="$logfile"
}

# ---------------------------------------------------------------------------
# WSL / Windows 桌面检测
#   detect_desktop —— 输出 Windows 桌面的 WSL 路径（找不到输出空）
#   优先 cmd.exe %USERPROFILE%（覆盖中文系统"桌面"重定向等场景），
#   回退扫描 /mnt/c/Users/*/Desktop（排除 Default/Public/All Users 等非个人目录）
# ---------------------------------------------------------------------------
detect_desktop() {
	local desktop=""
	if command -v cmd.exe >/dev/null 2>&1 && command -v wslpath >/dev/null 2>&1; then
		local win_profile
		win_profile="$(cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r\n' || true)"
		if [ -n "$win_profile" ]; then
			desktop="$(wslpath -u "$win_profile" 2>/dev/null || true)/Desktop"
			if [ ! -d "$desktop" ]; then
				desktop=""
			fi
		fi
	fi
	if [ -z "$desktop" ] && [ -d /mnt/c/Users ]; then
		local d u
		for d in /mnt/c/Users/*/Desktop; do
			u="${d#/mnt/c/Users/}"; u="${u%%/*}"
			case "$u" in
				Default*|Public|All\ Users|Administrator) continue ;;
			esac
			if [ -d "$d" ] && [ -w "$d" ]; then
				desktop="$d"
				break
			fi
		done
	fi
	[ -n "$desktop" ] && [ -d "$desktop" ] && printf '%s\n' "$desktop"
}

# ---------------------------------------------------------------------------
# 产物目录解析
#   resolve_out_dir —— 按优先级输出产物目录：
#     1. 环境变量 OUT_DIR 已设置（CI 用 upload/ 等）→ 直接使用
#     2. 检测到 Windows 桌面 → <桌面>/ax9000_firmware
#     3. 否则 → <仓库根>/ax9000_firmware
# ---------------------------------------------------------------------------
AX9000_OUT_NAME="ax9000_firmware"

resolve_out_dir() {
	if [ -n "${OUT_DIR:-}" ]; then
		printf '%s\n' "$OUT_DIR"
		return 0
	fi
	local desktop
	desktop="$(detect_desktop || true)"
	if [ -n "$desktop" ]; then
		printf '%s\n' "$desktop/$AX9000_OUT_NAME"
	else
		printf '%s\n' "$AX9000_ROOT/$AX9000_OUT_NAME"
	fi
}

# ---------------------------------------------------------------------------
# 醒目打印最终产物位置（构建收尾时调用）
#   print_out_banner <目录> —— 高亮边框打印目录路径
# ---------------------------------------------------------------------------
print_out_banner() {
	local dir="$1"
	local line
	line="$(printf '═%.0s' $(seq 1 $(( ${#dir} + 8 ))))"
	printf '\n\033[1;36m%s\033[0m\n' "$line"
	printf '\033[1;36m║\033[0m  \033[1;33m📦 固件产物目录\033[0m\n'
	printf '\033[1;36m║\033[0m  \033[1m%s\033[0m\n' "$dir"
	printf '\033[1;36m%s\033[0m\n' "$line"
}

# ---------------------------------------------------------------------------
# WSL 继承的 Windows PATH 清洗（OpenWrt rules.mk 按空格拆 PATH 会出错）
# ---------------------------------------------------------------------------
clean_path() {
	local newpath="" p
	local IFS=':'
	for p in $PATH; do
		[ -z "$p" ] && continue
		case "$p" in
			/*)
				case "$p" in
					*" "*) warn "PATH 中含空格的目录已移除：$p" ;;
					*)     newpath="${newpath:+${newpath}:}$p" ;;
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