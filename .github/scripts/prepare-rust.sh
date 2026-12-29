#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

# ---------------------------------------------------------------------------
# smartdns 48.5+ 的 Rust UI 兼容处理
# feeds/packages 的 smartdns Makefile 会无条件 include rust-values.mk /
# rust-package.mk，但当前源码树与 feeds 中都没有 rust 编译器包
# （feeds/packages/lang/rust 不存在，include/rust-*.mk 也不存在），
# 于是编译 smartdns 时直接 "No rule to make target .../rust-package.mk"。
# 本仓库的 SmartDNS UI 由 Files/ 预置提供、不构建 smartdns-ui，
# 因此把这两行降级为可选 include（-include）即可。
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
[ -f "$RUST_MAKEFILE" ] || exit 0

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPORT_DIR="${GITHUB_WORKSPACE:-$PWD}/build-reports"
mkdir -p "$REPORT_DIR"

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
	echo "rustup not found, falling back to OpenWrt source rust build (ci-llvm=false)"
	sed -i 's/ci-llvm=true/ci-llvm=false/g' "$RUST_MAKEFILE" || true
	exit 0
fi

PATH="$(dirname "$RUSTUP_BIN"):$PATH"
export PATH
RUST_TOOLCHAIN=$(rustup show active-toolchain | awk '{print $1}')
rustup target add --toolchain "$RUST_TOOLCHAIN" "$RUST_TARGET"
RUST_ROOT=$(rustup run "$RUST_TOOLCHAIN" rustc --print sysroot)

{
	printf 'CI_RUST_ROOT:=%s\n' "$RUST_ROOT"
	cat "$SCRIPT_DIR/rust-prebuilt.mk"
} > "$RUST_FEED/ci-prebuilt.mk"
sed -i '/^include \.\/ci-prebuilt\.mk$/d; /^$(eval $(call HostBuild))$/i include ./ci-prebuilt.mk' "$RUST_MAKEFILE"

printf 'Using prebuilt Rust %s for target %s\n' "$RUST_TOOLCHAIN" "$RUST_TARGET" | tee "$REPORT_DIR/rust-toolchain.txt"
