#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# 步骤 06：Host 工具链准备 —— 吸收自 .github/scripts/prepare-build-host.sh
# 与 prepare-rust.sh。会在 wrt/.config 与源码树中写入工具链配置，
# 因此必须在 07_defconfig 之前完成，且失败不中止（回退源码编译）。
# 环境变量：WRT_DIR LOG_DIR；SKIP_HOST=1 跳过。
# 报告输出：$LOG_DIR/host-toolchains.txt、$LOG_DIR/rust-toolchain.txt
set -euo pipefail

_STEP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common.sh
source "$_STEP_DIR/../common.sh"
step_init

ASSETS_DIR="$AX9000_ROOT/script/assets"

if [ "${SKIP_HOST:-0}" -eq 1 ]; then
	log "已指定 SKIP_HOST，跳过工具链准备"
	exit 0
fi

mkdir -p "$LOG_DIR"
cd "$WRT_DIR"

# ---------------------------------------------------------------------------
# 1. prepare-build-host：用宿主 Go / LLVM BPF 引导（吸收自 prepare-build-host.sh）
# ---------------------------------------------------------------------------
if command -v go >/dev/null 2>&1 && command -v llvm-config >/dev/null 2>&1; then
	log "准备 host 工具链（Go / LLVM BPF）"

	GO_ROOT=$(go env GOROOT)
	if [ -x "$GO_ROOT/bin/go" ]; then
		# 用 Runner/宿主的 Go 引导 feed 固定的 host 编译器
		sed -i '/^CONFIG_GOLANG_BUILD_BOOTSTRAP=/d; /^# CONFIG_GOLANG_BUILD_BOOTSTRAP is not set$/d; /^CONFIG_GOLANG_EXTERNAL_BOOTSTRAP_ROOT=/d' .config
		printf '# CONFIG_GOLANG_BUILD_BOOTSTRAP is not set\nCONFIG_GOLANG_EXTERNAL_BOOTSTRAP_ROOT="%s"\n' "$GO_ROOT" >> .config

		# 关闭 host Python PGO 加速 host 工具链构建（target Python 标志不受影响）
		PYTHON_MAKEFILE=feeds/packages/lang/python/python3/Makefile
		if [ -f "$PYTHON_MAKEFILE" ]; then
			sed -i '/^HOST_CONFIGURE_ARGS[[:space:]]*+=/,/^$/s/--enable-optimizations/--disable-optimizations/' "$PYTHON_MAKEFILE" || true
		fi

		LLVM_ROOT=$(llvm-config --prefix)
		if [ -x "$LLVM_ROOT/bin/clang" ] && [ -x "$LLVM_ROOT/bin/llc" ]; then
			sed -i '/^CONFIG_BPF_TOOLCHAIN_/d; /^# CONFIG_BPF_TOOLCHAIN_.* is not set$/d' .config
			printf 'CONFIG_BPF_TOOLCHAIN_HOST=y\nCONFIG_BPF_TOOLCHAIN_HOST_PATH="%s"\n' "$LLVM_ROOT" >> .config
		fi

		{
			"$GO_ROOT/bin/go" version
			printf 'Go bootstrap root: %s\n' "$GO_ROOT"
			printf 'BPF LLVM prefix: %s\n' "$LLVM_ROOT"
			"$LLVM_ROOT/bin/clang" --version
		} | tee "$LOG_DIR/host-toolchains.txt"
	fi
else
	warn "未检测到 Go/llvm-config，跳过 host 工具链引导（OpenWrt 将自行编译，耗时显著增加）"
fi

# ---------------------------------------------------------------------------
# 2. prepare-rust：smartdns 的 Rust UI 兼容处理 + 预编译 Rust 工具链
#    （吸收自 prepare-rust.sh；rust-prebuilt.mk 位于 script/assets/）
# ---------------------------------------------------------------------------
# smartdns 48.5+ 的 Rust UI 兼容：源码树无 rust 编译器包时把 include 降级为可选
SMARTDNS_MK="$PWD/feeds/packages/net/smartdns/Makefile"
if [ -f "$SMARTDNS_MK" ] && [ ! -f "$PWD/include/rust-package.mk" ]; then
	if grep -q '^CONFIG_PACKAGE_smartdns-ui=y' "$PWD/.config" 2>/dev/null; then
		echo "WARNING: smartdns-ui 已启用，但源码树缺少 include/rust-*.mk，Rust 阶段可能失败" >&2
	fi
	if grep -qE '^include \$\(INCLUDE_DIR\)/rust-(values|package)\.mk' "$SMARTDNS_MK"; then
		sed -i -E 's#^include (\$\(INCLUDE_DIR\)/rust-(values|package)\.mk)$#-include \1#' "$SMARTDNS_MK"
		echo "smartdns: 源码树未提供 rust mk，已把 rust-values/rust-package include 降级为可选"
	fi
fi

RUST_FEED="$PWD/feeds/packages/lang/rust"
RUST_MAKEFILE="$RUST_FEED/Makefile"
if [ -f "$RUST_MAKEFILE" ]; then
	log "准备 Rust 预编译工具链"
	RUST_TARGET=$(make --no-print-directory -s -f - TOPDIR="$PWD" ci-rust-target <<'MAKE'
include $(TOPDIR)/rules.mk
include $(TOPDIR)/feeds/packages/lang/rust/rust-values.mk
.PHONY: ci-rust-target
ci-rust-target:
	@printf '%s\n' '$(RUSTC_TARGET_ARCH)'
MAKE
	)
	RUSTUP_BIN=$(command -v rustup || true)
	if [ -z "$RUSTUP_BIN" ]; then
		for candidate in "$HOME/.cargo/bin/rustup" /usr/bin/rustup; do
			if [ -x "$candidate" ]; then RUSTUP_BIN=$candidate; break; fi
		done
	fi
	if [ -z "$RUSTUP_BIN" ]; then
		log "rustup not found, falling back to OpenWrt source rust build (ci-llvm=false)"
		sed -i 's/ci-llvm=true/ci-llvm=false/g' "$RUST_MAKEFILE" || true
	else
		PATH="$(dirname "$RUSTUP_BIN"):$PATH"
		export PATH
		RUST_TOOLCHAIN=$(rustup show active-toolchain | awk '{print $1}')
		rustup target add --toolchain "$RUST_TOOLCHAIN" "$RUST_TARGET"
		RUST_ROOT=$(rustup run "$RUST_TOOLCHAIN" rustc --print sysroot)

		{
			printf 'CI_RUST_ROOT:=%s\n' "$RUST_ROOT"
			cat "$ASSETS_DIR/rust-prebuilt.mk"
		} > "$RUST_FEED/ci-prebuilt.mk"
		sed -i '/^include \.\/ci-prebuilt\.mk$/d; /^$(eval $(call HostBuild))$/i include ./ci-prebuilt.mk' "$RUST_MAKEFILE"

		printf 'Using prebuilt Rust %s for target %s\n' "$RUST_TOOLCHAIN" "$RUST_TARGET" | tee "$LOG_DIR/rust-toolchain.txt"
	fi
else
	log "源码树无 rust feed，跳过 Rust 工具链准备"
fi

log "Host 工具链准备完成"