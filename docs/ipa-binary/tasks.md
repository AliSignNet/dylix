# 任务清单：可执行文件 / 未签名 IPA（对应 spec.md）

执行顺序 = 编号顺序。每步完成后做一次自检（括号配平 / 符号引用 / 键同步）。

1. [x] 新增 `App/AppPackage.h`、`App/AppPackage.m`
   - `TMCOutputKindForConfig`、`TMCAppBundleMetadata`、`TMCAssembleAppBundle`、`TMCWriteIPA`
   - libarchive ZIP；`Payload/<exe>.app/`；主程序 0755、其余 0644；跳过符号链接
   - 文件头加 `SPDX-License-Identifier: GPL-3.0-or-later`

2. [x] `App/OutputNaming.m` / `.h`
   - `TMCDefaultOutputPattern`：`ipa` → `{name}_{version}`、`binary` → `{name}`
   - `TMCEffectiveBuildOptions`：解析 `outputKind`、`appBundleIdentifier`、`appDisplayName`、`appVersion`、`appBuildNumber`、`appExecutable`、`exportIPA`、`outputPattern-ipa`、`outputPattern-binary`（含 `Studio*` 全局回退）
   - `TMCOutputFilename`：空扩展名返回纯名
   - `TMCOutputContext`：增加 `bundleID`

3. [x] `App/DylibSignature.h`
   - 抽出 `TMCValidateMachOSignature(data, filetype, kind, error)`，文案参数化
   - `TMCValidateDylibSignature` 保持兼容；新增 `TMCValidateExecutableSignature`

4. [x] `App/RuntimeDiagnostics.m`
   - `RuntimeSections` 允许 `MH_EXECUTE`（L16）

5. [x] `App/main.m`
   - import `AppPackage.h`
   - L591 后：`outputKind` / `standalone` / `appMetadata`
   - L683-691：`binaryName`、`ipaName` 与命名失败分支
   - L740-746：按 kind 构造链接参数；standalone 加 `-execute`、`-e _main`、`-rpath @executable_path/Frameworks`、`-adhoc_codesign`，不加 `-undefined dynamic_lookup`，不走 `TMCPackageLinkArguments`
   - L773：arm64e 校验改用 `linkedName`
   - L777-778：按 kind 选择签名校验函数
   - L782-793：`linkedName` 替换 dylib 引用；`shouldPackage` 限定 dylib
   - deb 分支后新增 standalone 产物分支（executable / app+ipa）
   - L836-837：`exportDylib` 清理加 `!standalone`
   - report：`outputKind`、`app`、`outputNaming.binary/ipa`

6. [x] `App/Studio.m`
   - `ValidateProjectOptions`（L58-79）新增键校验与 `outputKind` 枚举
   - `StudioBuildPreferences` 追加 section 4（5 行）：输出类型 / Bundle ID / 显示名称 / 版本号 / 导出未签名 IPA
   - `numberOfSections`、`numberOfRows`、`titleForHeader/Footer`
   - 属性、`persistSettings`、`preferenceState`、`restoreState`、`refreshChoices` 同步
   - 不移动既有 section 0–3 的索引

7. [x] `App/ArchiveImport.m`（L255-264）
   - 数组键 + `appResources`；字符串键 + 新键；布尔键 + `exportIPA`；`outputKind` 枚举校验

8. [x] `App/AI/Tools/TFAIAppControls.m`
   - `Fields()` / `Keys()` / `TFAIAppState()` / `TFAIValidateAppSettings` 增加新字段与校验

9. [x] `scripts/build.py`（L208）
   - 链接清单加入 `App/AppPackage.m`

10. [x] `tests/BuildOptionsTests.m`（可选但推荐）
    - 断言默认 `outputKind=dylib`、`outputPattern-ipa`/`outputPattern-binary` 默认值、项目/全局覆盖

11. [x] Windows 静态验证
    - `python -m py_compile scripts/build.py`
    - 键同步 grep（4 处 + AppPackage）
    - 括号/引号配平脚本（临时目录，不入库）
    - `git diff --stat` 复核文件范围
    - `AppPackage.h` 声明与 `.m` 定义一致性

12. [x] 汇报
    - 列出已改文件与行为矩阵（dylib/executable/app）
    - 明确未执行项：macOS 编译、Xcode 工程构建、真机安装、GPL 源码公开义务

## 验收标准

- 不设置新键时，构建行为与 1.1.4 一致（默认 `dylib`）。
- `outputKind=executable` 产出无扩展名 `MH_EXECUTE` 文件。
- `outputKind=app` 产出 `<exe>.app`（含合法 Info.plist），`exportIPA` 为真时产出 `Payload/<exe>.app/` 结构的未签名 `.ipa`。
- 文件名模板、签名校验、符号裁剪对两种新产物均生效。
- 既有测试文件的断言不被破坏。
