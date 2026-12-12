# SpiderMonkey MSVC 静态构建

为 `x86_64-pc-windows-msvc` 宿主提供 release、动态 CRT `/MD` 的
`js_static.lib`、`jsrust.lib`、`aistudio_mozjs_shim.lib` 和完整头文件。
消费端只需 MSVC 链接器，不需要 Go、Node 或 C++ 编译工具链。

**只有通过 CI 冒烟测试并发布的 Release 才是可用交付物；源码仓库本身不代表构建已通过。**

## 版本与来源

固定 AIStudio2API `9b694a6b7c6439db1767a577994dfcc87a3cf588`。
其 `.github/workflows/build.yml` 将 `SPIDERMONKEY` 固定为
`v152.0.4-aistudio2api.1`，对应 Mag1cFall/firefox 提交
`e297ff009d3b9afee0e223c02ae3271ef24d51b6`。
该提交的上游说明为 `FIREFOX_152_0_4_RELEASE` 加 AIStudio2API 补丁，
不是无补丁的 Mozilla 152，也不是任意 Camoufox 最新版本。

核验依据：

- 原 Windows MinGW 包 SHA256：
  `942a3b57b202f899d799cac678b7471d01d0b34714070f0810c18fca37ffd721`；
  本地输入与 GitHub Release asset digest 一致。
- `include/js-config.h` 给出 `MOZJS_MAJOR_VERSION=152`、`MOZJS_MINOR_VERSION=0`；
  已有 DLL 包含 `JavaScript-C152.0.4`。
- 补丁增加 `mozjs_set_camou_locale`、`mozjs_delete_global_property`，
  修改宿主全局构造器与脚本调用栈行为。补丁原文保存在 `patches/`。
- `source-lock.json` 固定源码 URL、提交、下载 SHA256、补丁和 shim 哈希。
  下载的是**已经包含补丁**的提交归档；构建只做反向适用性检查，不重复打补丁。
- 另行应用并记录 `patches/msvc-full-archives.patch`：只移除 Mozilla 默认的
  `-llvmlibthin` 归档参数，生成 Microsoft `link.exe` 可消费、不依赖构建目录的完整静态库。

旧包未提供完整 `mozconfig`、`config.status` 或 configure 日志。
因此本仓库**不声称还原了旧包的完整 configure 命令**。
`config/mozconfig` 明确记录新构建参数：standalone JS shell、静态 JS API、
非 debug、Intl、禁用 ctypes；MSVC ABI、动态 CRT 和链接器是有意变更。
最终实际配置与工具链版本记录在 `build-receipt.json`。

## CI 与复现

GitHub Actions 使用 `windows-latest`，MozillaBuild 4.2.1、Mozilla bootstrap
取得的 clang-cl、Rust 1.90.0 和 MSVC 14.44 的 Microsoft `link.exe`。
源和 MozillaBuild 下载均先核对 SHA256；构建与缓存位于 `C:\sm-build`。
Visual Studio/SDK 和实际 clang 版本记录在构建回执中，不承诺跨 runner 字节一致。

在装有 Visual Studio x64 C++ 14.44 工具集（含同版 ATL/MFC）及 Windows SDK、Git、rustup 的独立 Windows
构建机，以 PowerShell 7 执行：

```powershell
$env:SM_BUILD_ROOT = 'C:\sm-build'
./scripts/prepare.ps1
```

脚本会安装 MozillaBuild 到 `C:\mozilla-build`。不要在已有工作目录上并发运行。
一次性 GitHub runner 缺少 14.44 ATL/MFC 时会自动补装；本地缺失则报错，不修改本地 VS。
固定 MSVC 14.44 是为了匹配源码所选 Mozilla Clang 20.1.8；
较新的 MSVC 14.52 STL 要求 Clang 22，不能混用。保留 STL hardening，
不使用关闭版本断言或关闭 hardening 的方式绕过工具链兼容检查。
可先手动触发 workflow 验证；推送 `v*` tag 会在构建成功后发布 Release。

CI 用 `cl.exe /TC /MD` 编译 `tests/smoke.c`，由 Microsoft `link.exe`
链接三个静态库，执行 `mz_init → mz_context_new → mz_global_new →
mz_evaluate("1+1")`，要求数字结果为 2。它不代表 Gateway 或 AI Studio 业务验收。

包内包含 `lib/`、`include/`、MPL-2.0 `LICENSE`、`NOTICE`、
AIStudio2API MIT 与 Mozilla 第三方许可证、`build-receipt.json`；
Release 另附 `SHA256SUMS`。完整链接日志和 CRT 检查作为 CI diagnostics 保存。

## Rust 消费端

校验 `SHA256SUMS`，解压 Release，将 `SPIDERMONKEY_MSVC_DIR` 指向包根目录。
`build.rs` 示例：

```rust
fn main() {
    let root = std::env::var("SPIDERMONKEY_MSVC_DIR")
        .expect("SPIDERMONKEY_MSVC_DIR must point to the verified archive");
    println!("cargo:rerun-if-env-changed=SPIDERMONKEY_MSVC_DIR");
    println!("cargo:rustc-link-search=native={root}/lib");
    for lib in ["aistudio_mozjs_shim", "js_static", "jsrust"] {
        println!("cargo:rustc-link-lib=static={lib}");
    }
    for lib in [
        "kernel32", "ws2_32", "winmm", "psapi", "dbghelp", "ntdll", "userenv",
        "bcrypt", "advapi32", "shell32", "ole32", "oleaut32", "uuid",
        "synchronization", "version", "user32", "crypt32", "delayimp",
    ] {
        println!("cargo:rustc-link-lib=dylib={lib}");
    }
}
```

最终宿主必须按 `mozjs.h` ABI 提供 `extern "C"` 的
`bool mzGoNative(uintptr_t, int32_t, mz_call*)`，shim 中保留此未解析符号。
宿主不得启用静态 CRT；C++ 运行库默认依赖由 archive 中的 MSVC 指令传递。
以上系统库列表与 `source-lock.json` 共用同一契约；若尚无成功 Release，
这只是待 CI 验证的链接输入，不是已验证的最小依赖集合。

上游代码保持原样，MIT 许可证见 `licenses/AIStudio2API-MIT.txt`；
SpiderMonkey 及修改按 MPL-2.0 和适用的第三方许可证分发。
