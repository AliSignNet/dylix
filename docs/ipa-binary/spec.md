# Dylix 二次开发规格：二进制可执行文件与未签名 IPA

- 上游：https://github.com/yangokok886/dylix （Release 1.1.4，commit 38b95e3c）
- 工作副本：`d:\阿狸小助手\dylix-src`
- 许可：GPL-3.0-or-later（`LICENSE` / `COPYRIGHT` 原样保留；新文件加 `SPDX-License-Identifier: GPL-3.0-or-later` 头）
- 已确认路线：Fork 并开源；同时支持「裸 arm64 可执行文件」与「App bundle / 未签名 IPA」；不做内置签名

## 1. 目标与非目标

目标：在本机（iPhone 上的 Dylix）内嵌 Clang/LLD 14 工具链中，新增两种产物，与现有 tweak(dylib/deb) 流程并存：

1. `outputKind = executable`：链接出 `MH_EXECUTE` 裸二进制（无扩展名），可 ad-hoc 签名。
2. `outputKind = app`：链接出 `MH_EXECUTE` 主程序，组装最小 `.app`（生成 Info.plist、复制资源），再打包为**未签名** `.ipa`（`Payload/<Name>.app/...`）。

非目标（明确不做）：
- 不做 IPA/App 重签名、不处理描述文件、不做 trustcache 安装。
- 不自动嵌入第三方动态框架（`Frameworks/` 需用户通过 `appResources` 提供）。
- 不引入新第三方依赖：ZIP 复用已链接的 libarchive（`Vendor/libarchive-headers`）。
- 不改 deb/tweak 默认行为；不设置 `outputKind` 时完全等价于 1.1.4。

## 2. 配置契约（MobileCompiler.json）

新增键（全部可选，缺省即 1.1.4 行为）：

| 键 | 类型 | 默认 | 校验 |
| --- | --- | --- | --- |
| `outputKind` | string | `dylib` | 枚举 `dylib` / `executable` / `app` |
| `appBundleIdentifier` | string | `com.example.<小写产品名>` | `^[A-Za-z0-9][A-Za-z0-9.-]*$`，含至少一个 `.`，≤155 字节 |
| `appDisplayName` | string | 产品名 | 非空，≤64 字符，无控制符 |
| `appVersion` | string | `1.0.0` | `^[0-9]+(\.[0-9]+){0,2}$` |
| `appBuildNumber` | string | `1` | `^[0-9]{1,6}$` |
| `appExecutable` | string | 清洗后的产品名 | `^[A-Za-z0-9_-]{1,60}$` |
| `appResources` | array<string> | `[]` | 相对路径、非绝对、无 `..`、不得越出工程根 |
| `exportIPA` | bool | `app` 时 `YES`，其余忽略 | 仅布尔 |
| `outputPattern-ipa` | string | `{name}_{version}` | 走现有 `TMCOutputFilename` 校验 |
| `outputPattern-binary` | string | `{name}` | 同上，扩展名为空 |

全局默认键（无项目覆盖时生效）：`StudioOutputKind`、`StudioAppBundleIdentifier`、`StudioAppDisplayName`、`StudioAppVersion`、`StudioExportIPA`、`StudioOutputPattern-ipa`、`StudioOutputPattern-binary`。

四/五处校验必须同步（见 tasks.md）：`TMCEffectiveBuildOptions`、`ValidateProjectOptions`（Studio.m）、`TMCPrepareImportedProject`（ArchiveImport.m）、`TFAIAppControls`（AI 设置 schema + 值校验）。

## 3. 命名与产物位置

- 裸可执行文件：`<build>/<TMCOutputFilename(outputPattern-binary, "", ctx)>`，无扩展名。
- App：链接中间产物写 `<build>/.app-stage/<appExecutable>`；组装为 `<build>/<appExecutable>.app/`；IPA 写 `<build>/<ipaName>`。
- 文件名模板：`TMCOutputFilename` 新增「空扩展名返回纯名（无尾点）」分支。
- `TMCDefaultOutputPattern` 新增：`ipa → "{name}_{version}"`，`binary → "{name}"`。
- `TMCOutputContext` 新增 `bundleID`（由 `TMCAppBundleMetadata` 推导），命名模板可用 `{bundleID}`。

## 4. 链接与签名行为（App/main.m）

现有链接基座（`App/main.m` L740）改为按 `outputKind` 分支：

- `dylib`：保持原样（`-dylib`、`-install_name`、`-rpath`、`-undefined dynamic_lookup`，再过 `TMCPackageLinkArguments`）。
- `executable` / `app`：
  - `ld64.lld -execute -arch <cpu> -platform_version ios <min> <sdk> -syslibroot <sdk> -lSystem -lobjc -lc++ -framework Foundation -framework UIKit -F <vendorFrameworks> -e _main -rpath @executable_path/Frameworks -adhoc_codesign`
  - 不加 `-undefined dynamic_lookup`（App 必须完整解析符号），不再走 `TMCPackageLinkArguments`。
- 输出路径：`executable` 直接输出到 build 根；`app` 输出到 `.app-stage/`。
- `arm64e` 防护（L773）改为对「当前链接产物」校验，错误文案从“动态库”改为“产物”。

签名校验（`App/DylibSignature.h`）：
- 新增 `TMCValidateMachOSignature(NSData *, uint32_t filetype, NSString *kind, NSError **)`，把原 `TMCValidateDylibSignature` 的实现参数化（`h.filetype` 期望值 + 文案中的“动态库”替换为传入 kind）。
- 保留 `TMCValidateDylibSignature` 作为 `MH_DYLIB` 包装；新增 `TMCValidateExecutableSignature` 作为 `MH_EXECUTE` 包装。
- 非 `dylib` 产物在校验后如失败，删除产物并置 `toolSuccess=NO`。

符号裁剪（`App/SymbolProcessing.inc` + `App/RuntimeDiagnostics.m`）：
- `RuntimeSections` 的 `h.filetype!=MH_DYLIB` 判断放宽为「既非 `MH_DYLIB` 也非 `MH_EXECUTE` 才失败」。
- 其余裁剪、`TFReleaseSymbolIndex`、`DebugSymbols/` 完整副本逻辑复用；对 App 先裁剪再进 bundle。

## 5. 新增模块 `App/AppPackage.h` / `App/AppPackage.m`

导出 API（全部 C 函数，风格与 `DebPackage.h` 一致）：

```objc
NSString *TMCOutputKindForConfig(NSDictionary *config);                 // dylib | executable | app
NSDictionary *TMCAppBundleMetadata(NSDictionary *config, NSString *product, NSString *minimumOS);
// -> @{@"bundleID", @"displayName", @"executable", @"version", @"build", @"minimumOS"}
BOOL TMCAssembleAppBundle(NSString *build, NSString *stagedExecutable, NSDictionary *metadata,
                          NSDictionary *config, NSString *projectRoot, NSString *appPathOut,
                          FILE *log, NSError **error);                    // 生成 <build>/<exe>.app
BOOL TMCWriteIPA(NSString *appBundlePath, NSString *ipaPath, NSError **error);
```

实现要点：
- `TMCAppBundleMetadata`：按第 2 节规则清洗/回退；`minimumOS` 直接来自 `TMCSDKBuildSettings` 的 deploymentTarget。
- `TMCAssembleAppBundle`：
  - 创建 `<build>/<executable>.app`，把 staged 主程序移入并设 `0755`；其余资源 `0644`。
  - 写 XML `Info.plist`，键：`CFBundleDevelopmentRegion=en`、`CFBundleExecutable`、`CFBundleIdentifier`、`CFBundleInfoDictionaryVersion=6.0`、`CFBundleName`、`CFBundleDisplayName`、`CFBundlePackageType=APPL`、`CFBundleShortVersionString`、`CFBundleVersion`、`CFBundleSupportedPlatforms=[iPhoneOS]`、`MinimumOSVersion`、`UIDeviceFamily=[1,2]`、`LSRequiresIPhoneOS=true`、`DTPlatformName=iphoneos`、`DTSDKName=iphoneos<SDK>`。
  - 按 `appResources` 复制（文件或目录），保留相对层级；路径非法/不存在 → 报错、整体失败。
  - 失败时清理半成品 `.app`；成功后由调用方删除 `.app-stage`。
- `TMCWriteIPA`：
  - `archive_write_new` → `archive_write_set_format_zip` → `archive_write_set_options("zip:compression=deflate")` → `archive_write_open_filename`。
  - 仅写入普通文件，路径 `Payload/<AppName>.app/<相对路径>`；主程序 `0755`，其余 `0644`；跳过符号链接（防路径穿越）。
  - 失败删除残留文件并返回错误；IPA 为**未签名**，仅含 `Payload/`。

## 6. 构建主流程变更（App/main.m 精确改动）

- L591 后：`NSString *outputKind=TMCOutputKindForConfig(config); BOOL standalone=![outputKind isEqual:@"dylib"];`
- L683-691：追加 `binaryName` / `ipaName` 解析；命名失败分支覆盖 standalone。
- L740-746：按第 4 节分支构造 `link`，`linkedName` 作为 `-o` 目标。
- L773：arm64e 检查使用 `linkedName`。
- L777-778：先裁剪再按 kind 校验签名。
- L782-793：`artifacts`/`imagePaths` 首项改 `linkedName`；`shouldPackage = package && !standalone`；`toolSuccess&&!shouldPackage` 分支加 `!standalone`。
- 新增 standalone 产物分支（在 deb 分支之后）：
  - `executable`：把 `linkedName` 加入 `namedArtifacts`，`report[@"success"]=@YES`。
  - `app`：`TMCAssembleAppBundle` → bundle 名称入 `namedArtifacts`；`exportIPA` 为真时 `TMCWriteIPA`，IPA 入 `namedArtifacts` 并设 `self.lastPackage`。
  - 任一失败 → `report[@"packageError"]`，`success=NO`。
- L836-837：`exportDylib` 清理逻辑加 `!standalone` 前置条件。
- `report["outputNaming"]` 增加 `binary`/`ipa`；`report` 增加 `outputKind`、`app`（metadata 摘要）。

## 7. UI（App/Studio.m `StudioBuildPreferences`）

追加第 4 个 section「App / 可执行文件（本机编译）」，**不改动既有 section 0–3 的索引与行数**（保护 `TMCStudioBuildPreferencesRegression`）：

| 行 | 内容 | 交互 |
| --- | --- | --- |
| 0 | 输出类型：动态库 / 可执行文件 / App | ActionSheet；项目可「跟随全局」 |
| 1 | Bundle ID | `StudioValueEditor` |
| 2 | 显示名称 | `StudioValueEditor` |
| 3 | 版本号 | `StudioValueEditor` |
| 4 | 导出未签名 IPA | `UISwitch`（仅 App 生效） |

- `numberOfSections` 4→5；section 4 行数 5；新增 header/footer 文案。
- 新增属性：`outputKind`、`bundleID`、`displayName`、`version`、`exportIPA`。
- `persistSettings` / `preferenceState` / `restoreState` / `refreshChoices` 同步；项目写 `MobileCompiler.json`，全局写 `Studio*` 键。
- 校验失败用既有 `Message()` 提示；Bundle ID/版本非法时拒绝保存。

## 8. AI 控制与导入

- `TMCEffectiveBuildOptions`（`App/OutputNaming.m`）解析第 2 节全部新键（含全局默认）。
- `App/AI/Tools/TFAIAppControls.m`：`Fields()` 增加 `outputKind`（enum）、`appBundleIdentifier`、`appDisplayName`、`appVersion`、`exportIPA`；`Keys()` 映射到 `Studio*`；`TFAIAppState()` 默认值；`TFAIValidateAppSettings` 增加枚举与 Bundle ID 校验。
- `App/ArchiveImport.m`（L255-264）：数组键加 `appResources`，字符串键加第 2 节新键，布尔键加 `exportIPA`，新增 `outputKind` 枚举校验。
- `App/Studio.m ValidateProjectOptions`（L58-79）：同上，保持与 ArchiveImport 一致。
- `scripts/build.py`（L208）：产品链接清单加入 `App/AppPackage.m`。

## 9. 兼容性与回归保护

- 未设置新键 → `outputKind=dylib`，链接参数、命名、deb 流程逐字节等价。
- `TMCEffectiveBuildOptions` 只新增键，不改既有键语义；`BuildOptionsTests.m` 现有断言不受影响。
- `TMCOutputFilename` 仅在扩展名为空时改变行为，既有调用均传非空扩展名。
- `RuntimeSections` 放宽不改变 dylib 校验路径。
- 新增 `TMCValidateMachOSignature` 后，`TMCValidateDylibSignature` 的判定逻辑与错误码保持等价。

## 10. 验证计划

Windows（本机实际执行）：
1. `python -m py_compile scripts/build.py`。
2. 键同步检查：新键在 `OutputNaming.m` / `Studio.m` / `ArchiveImport.m` / `TFAIAppControls.m` 中均出现。
3. 语法结构检查：对改动文件做「去字符串/注释后的括号配平」脚本检查（脚本放临时目录，不入库）。
4. 交叉引用检查：`AppPackage.h` 的每个函数在 `.m` 有定义、在 `main.m` 有声明使用；`build.py` 含 `App/AppPackage.m`。
5. `git diff --stat` 复核仅动预期文件。

macOS / 真机（**本次不执行，交付时明确告知**）：
6. `python3 scripts/build.py --sdk-root LocalSDKs/iPhoneOS26.0.sdk` 出未签名 IPA。
7. 既有回归：`OutputNamingTests`、`BuildOptionsTests`、`PackageLinkingTests`、`DylibSignatureTests`、`RuntimeDiagnosticsTests`、`test_release_symbols.py`。
8. 新产物验收：`file` 应为 `Mach-O 64-bit executable arm64`；`otool -l` 含 `LC_MAIN`、`LC_CODE_SIGNATURE`；`.app/Info.plist` 可 `plutil -lint`；IPA 可 `unzip -l` 看到 `Payload/*.app/`；`codesign --verify --strict` 通过 ad-hoc 校验。
9. 已签 IPA 安装依赖用户自己的签名工具，不在本规格范围。

## 11. 风险与限制（需用户知晓）

- Windows 无法编译 iOS 产物，本规格只保证静态一致性与结构正确；链接/打包需 macOS + Xcode 实测。
- 内嵌 LLD 14 对 `-execute` 的 `LC_MAIN`/PIE 行为需实测；若异常，回退方案是在 `AppPackage` 内后处理 Mach-O 头（不在本规格默认范围）。
- 裸可执行文件在 iOS 上不能直接运行（无 UIApplication 生命周期），仅作为编译产物/研究用途；IPA 仍需重签名后安装。
- App bundle 仅最小结构，不含图标、启动图、Swift runtime、第三方 `Frameworks/` 自动嵌入。
- 按 GPL-3.0-or-later，分发衍生 IPA/App 时必须提供对应源码。

## 12. 需要批准

批准本规格后按 `tasks.md` 顺序执行；执行阶段仅做代码改动 + Windows 静态验证，不执行 macOS 构建与真机安装。
