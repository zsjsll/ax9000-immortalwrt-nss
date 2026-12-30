#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 08：下载软件包源码并完整编译。
# 环境变量：WRT_DIR JOBS；DO_CLEAN=1 编译前执行 make clean。
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

if [ "${DO_CLEAN:-0}" -eq 1 ]; then
	log "执行 make clean"
	( cd "$WRT_DIR" && make clean )
fi

log "下载软件包源码"
( cd "$WRT_DIR" && make download -j"$JOBS" ) || ( cd "$WRT_DIR" && make download -j1 V=s )

log "开始编译（首次约 1.5~3 小时，视 CPU 与缓存而定）"
( cd "$WRT_DIR" && make -j"$JOBS" ) || ( cd "$WRT_DIR" && make -j1 V=s )

log "编译完成"