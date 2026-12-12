#!/usr/bin/env bash
set -euo pipefail

repo="$(cygpath -u "$SM_REPO")"
root="$(cygpath -u "$SM_BUILD_ROOT")"
export MOZBUILD_STATE_PATH="$SM_BUILD_ROOT/mozbuild"
export MOZCONFIG="$SM_REPO/config/mozconfig"
export MACH_NO_TERMINAL=1
export MOZ_AUTOMATION=1
export PYTHONUTF8=1
export RUSTUP_TOOLCHAIN=1.90.0
export RUSTFLAGS="-C target-feature=-crt-static"
export CARGO_BUILD_JOBS=6
cd "$root/source"

# 固定源归档已含补丁。反向检查只验证，不再次应用或撤销补丁。
git apply --reverse --check "$repo/patches/aistudio2api.patch"
# 仅下载 Mozilla 私有构建工具，禁止 bootstrap 改系统设置或 Defender 排除项。
python3 mach --no-interactive bootstrap --application-choice=js --no-system-changes

clang="$(cygpath -u "$MOZBUILD_STATE_PATH")/clang/bin/clang-cl.exe"
test -f "$clang"
export CC="$(cygpath -m "$clang")"
export CXX="$CC"
export HOST_CC="$CC"
export HOST_CXX="$CC"
export LINKER="$SM_MSVC_LINK"
export HOST_LINKER="$SM_MSVC_LINK"
export CFLAGS="-MD"
export CXXFLAGS="-MD"
python3 mach build -j6
