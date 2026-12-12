#!/usr/bin/env bash
set -euo pipefail
trap 'printf "Build script failed at line %s (exit %s)\n" "$LINENO" "$?" >&2' ERR

repo="$(cygpath -u "$SM_REPO")"
root="$(cygpath -u "$SM_BUILD_ROOT")"
export MOZBUILD_STATE_PATH="$SM_BUILD_ROOT/mozbuild"
export MOZCONFIG="$SM_REPO/config/mozconfig"
export MACH_NO_TERMINAL=1
# 这是经 SHA256 校验的源归档，不是假冒带 VCS 元数据的 Mozilla CI checkout。
unset MOZ_AUTOMATION
export PYTHONUTF8=1
export RUSTUP_TOOLCHAIN=1.90.0
export RUSTFLAGS="-C target-feature=-crt-static"
export CARGO_BUILD_JOBS=6
cd "$root/source"

# 固定源归档已含补丁。反向检查只验证，不再次应用或撤销补丁。
git apply --reverse --check "$repo/patches/aistudio2api.patch"
# Microsoft link.exe 和下游分发需要完整 archive，不能使用指向构建目录的 thin archive。
git apply --check "$repo/patches/msvc-full-archives.patch"
git apply "$repo/patches/msvc-full-archives.patch"
# 由 configure 的 --enable-bootstrap 获取官方工具，不调用系统配置 bootstrap。
clang="$(cygpath -u "$MOZBUILD_STATE_PATH")/clang/bin/clang-cl.exe"
export CC="$(cygpath -m "$clang")"
export CXX="$CC"
export HOST_CC="$CC"
export HOST_CXX="$CC"
export LINKER="$SM_MSVC_LINK"
export HOST_LINKER="$SM_MSVC_LINK"
export CFLAGS="-MD"
export CXXFLAGS="-MD"
python3 mach --no-interactive configure
test -f "$clang"
python3 mach --no-interactive build -j6
