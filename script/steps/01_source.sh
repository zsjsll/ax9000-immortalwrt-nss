#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 01：准备 wrt/ 源码树 —— 已存在则复用/同步，不存在则自动 clone。
# 环境变量：
#   WRT_DIR（默认 <root>/wrt；CI 可指向 /mnt/build_wrt 符号链接）
#   WRT_REPO / WRT_BRANCH（源码仓库与分支）
#   SKIP_UPDATE_SOURCE=1  复用已有源码树，不强制同步远端
#   SKIP_CLEAN_SOURCE=1   跳过源码树 git 重置
#   FORCE=1               删除 .cache 与整个 wrt/ 后重新 clone（彻底重置）
# 写出状态：WRT_HASH WRT_DATE WRT_BRANCH（写入 $AX9000_STATE_FILE）
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

SKIP_UPDATE_SOURCE="${SKIP_UPDATE_SOURCE:-0}"
SKIP_CLEAN_SOURCE="${SKIP_CLEAN_SOURCE:-0}"
FORCE="${FORCE:-0}"

# 彻底重置：删除缓存与整个源码树，随后重新 clone
if [ "$FORCE" -eq 1 ]; then
	log "彻底重置：删除 $CACHE_DIR 与 $WRT_DIR（随后重新拉取源码并全量编译）"
	rm -rf "$CACHE_DIR" "$WRT_DIR"
fi

ensure_source() {
	if [ -f "$WRT_DIR/Makefile" ]; then
		if [ "$SKIP_UPDATE_SOURCE" -eq 0 ]; then
			log "同步源码到 origin/$WRT_BRANCH 最新（会丢弃本地未提交改动；SKIP_UPDATE_SOURCE=1 可跳过）"
			if git -C "$WRT_DIR" fetch --depth=1 origin "$WRT_BRANCH" \
				&& git -C "$WRT_DIR" reset --hard FETCH_HEAD; then
				log "源码已更新到 $(git -C "$WRT_DIR" rev-parse --short=10 HEAD)"
			else
				warn "源码拉取失败（网络异常？），继续使用现有源码"
			fi
		else
			log "已指定 SKIP_UPDATE_SOURCE：复用已有源码树 $WRT_DIR"
		fi
		return 0
	fi

	if [ -d "$WRT_DIR" ] && [ -n "$(ls -A "$WRT_DIR" 2>/dev/null)" ]; then
		die "目录 $WRT_DIR 已存在但不是有效源码树（缺少 Makefile），请先执行：mv $WRT_DIR ${WRT_DIR}.bak"
	fi

	log "未检测到源码树，自动拉取：$WRT_REPO ($WRT_BRANCH)"
	local tmp_clone
	tmp_clone="$(mktemp -d "$AX9000_ROOT/.wrt-clone.XXXXXX")"
	if ! git clone --depth=1 --single-branch --branch "$WRT_BRANCH" "$WRT_REPO" "$tmp_clone"; then
		rm -rf "$tmp_clone"
		die "源码拉取失败，请检查网络后重试"
	fi
	# wrt/ 可能已是符号链接（CI 指向大磁盘），删除链接本体而非目标内容
	if [ -L "$WRT_DIR" ]; then
		rm -f "$WRT_DIR"
	elif [ -d "$WRT_DIR" ]; then
		rmdir "$WRT_DIR" 2>/dev/null || true
	fi
	mv "$tmp_clone" "$WRT_DIR"
	log "源码已就绪：$(git -C "$WRT_DIR" rev-parse --short=10 HEAD)"
}

ensure_source

# 默认：把源码树恢复到干净基线（只清理未跟踪文件，不动 feeds/dl/build_dir）
if [ "$SKIP_CLEAN_SOURCE" -eq 0 ]; then
	log "重置源码树到干净基线（保留 feeds/dl/build_dir 等被忽略的构建数据；SKIP_CLEAN_SOURCE=1 可跳过）"
	git -C "$WRT_DIR" reset --hard >/dev/null 2>&1 || warn "git reset --hard 失败"
	# -ff 才能删除第三方包那种带 .git 的嵌套仓库目录
	git -C "$WRT_DIR" clean -ffd >/dev/null 2>&1 || warn "git clean -ffd 失败"
fi

# CI 专属：移除海外 Runner 访问缓慢的国内镜像源（STRIP_CN_MIRRORS=1 时启用）
if [ "${STRIP_CN_MIRRORS:-0}" -eq 1 ]; then
	local_mirrors="./scripts/projectsmirrors.json"
	if [ -f "$WRT_DIR/$local_mirrors" ] && command -v jq >/dev/null 2>&1; then
		jq --tab 'del(.[][] | select(test("\\.cn/|tencent|aliyun")))' \
			"$WRT_DIR/$local_mirrors" > "$WRT_DIR/$local_mirrors.tmp" && \
			mv "$WRT_DIR/$local_mirrors.tmp" "$WRT_DIR/$local_mirrors"
		log "已移除国内镜像源（STRIP_CN_MIRRORS）"
	fi
fi

# 写出运行期状态（CI 会把状态文件追加进 $GITHUB_ENV 供后续步骤/发版文案使用）
state_set WRT_HASH "$(git -C "$WRT_DIR" rev-parse --short=10 HEAD)"
state_set WRT_BRANCH "$WRT_BRANCH"
# WRT_DATE 只在首次生成（同一次构建链路内保持同一时间戳）
if [ -z "$(state_get WRT_DATE || true)" ]; then
	state_set WRT_DATE "$(TZ=Asia/Shanghai date +'%Y.%m.%d-%H%M')"
fi

log "源码树就绪：$WRT_DIR @ $(state_get WRT_HASH)"