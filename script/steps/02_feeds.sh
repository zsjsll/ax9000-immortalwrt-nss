#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 02：feeds update / install。
# 环境变量：WRT_DIR；SKIP_FEEDS=1 跳过本步。
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

if [ "${SKIP_FEEDS:-0}" -eq 1 ]; then
	log "已指定 SKIP_FEEDS，跳过 feeds 更新"
	exit 0
fi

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

log "feeds 就绪"