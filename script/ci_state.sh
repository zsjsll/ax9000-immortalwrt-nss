#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# CI 专用胶水：把 .cache/build-state.env 中的键值注入 $GITHUB_ENV。
#
# 为什么需要这个脚本：
#   CACHE_DIR / AX9000_STATE_FILE 是 common.sh 内部的普通变量（未 export），
#   而 GitHub Actions 每个 run: 块都是独立进程，子脚本里的赋值传不回来。
#   在 workflow 里直接写 cat "$CACHE_DIR/build-state.env" 会展开成
#   cat "/build-state.env"，静默失败，导致 WRT_DATE 等变量为空
#   （发版标签退化成 "ax9000-nss-"，GitHub 报 tag_name is not well-formed）。
#
# 用法：在 workflow 的 run: 块中调用 `bash script/ci_state.sh`。
set -euo pipefail

_self="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$_self/common.sh"

if [ ! -f "$AX9000_STATE_FILE" ]; then
	warn "状态文件不存在，跳过注入：$AX9000_STATE_FILE"
	exit 0
fi

if [ -z "${GITHUB_ENV:-}" ]; then
	warn "非 CI 环境（GITHUB_ENV 未设置），跳过注入：$AX9000_STATE_FILE"
	exit 0
fi

# 逐行注入，顺带剔除空行与可能的 \r，避免把脏值带进后续步骤
while IFS= read -r line || [ -n "$line" ]; do
	line="${line%$'\r'}"
	[ -n "$line" ] || continue
	case "$line" in
		'#'*) continue ;;
	esac
	printf '%s\n' "$line" >> "$GITHUB_ENV"
done < "$AX9000_STATE_FILE"

log "已注入状态文件到 \$GITHUB_ENV：$AX9000_STATE_FILE"