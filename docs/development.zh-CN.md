# Pop 开发指南

[← 回到 README](../README.zh-CN.md) · [English](development.md)

## 开发

需要 macOS 15+、Xcode 16+（推荐 Xcode 26）。

```bash
brew install xcodegen
cp Config/Local.xcconfig.example Config/Local.xcconfig   # 填上你的 DEVELOPMENT_TEAM
make open                                                # 生成 Pop.xcodeproj 并用 Xcode 打开
```

在 Xcode 里运行后：

1. 按提示在「系统设置 → 隐私与安全性 → 辅助功能」里打开 Pop；
2. 在任意 App 里选中一段英文，长按右键，就会看到翻译卡片；
3. 第一次翻译某个语言组合时，按卡片上的提示到「设置 → 翻译」下载离线语言包。

> **一定要用固定的开发证书签名**（在 `Local.xcconfig` 里设置 `DEVELOPMENT_TEAM`）。用「本地签名（-）」的话，每次重新编译系统都会把 Pop 当成新 App，辅助功能授权会失效，需要在 Pop 的「设置 → 通用」里点「清除旧的授权记录」（或者在系统设置里删掉 Pop）再重新授权。

**没有付费开发者账号？** 在 `Config/Local.xcconfig` 里加上下面两行，关掉 iCloud 能力后也能正常开发（iCloud 同步会显示为不可用）：

```
POP_ENTITLEMENTS = Pop/Resources/Pop-NoCloud.entitlements
CODE_SIGN_IDENTITY = -
```

常用命令：

```bash
make build   # 编译
make test    # 跑单元测试（内容识别、各种转换、计算器、圆盘几何、设置编解码与迁移、同步冲突判断、插件与脚本运行、插件库、剪贴板数据库、更新检查）
make app     # 在本机构建 Release 版 Pop.app（通用版，本地签名），输出在 build/app
make clean
```

每次推送代码，GitHub Actions 都会在 macOS 上生成工程、编译并运行测试（`.github/workflows/ci.yml`），检查翻译，然后真正启动一次 Release 包，再用本地的假发布把一键更新完整走一遍（校验和不对要拒绝、换了签名证书要拒绝、正常版本要替换并重新启动；本地签名和证书签名各测一遍）。

**沙盒验证包**（为上 Mac App Store 做准备，App Store 要求开 App Sandbox）：`POP_SANDBOX=1 scripts/build-app.sh 99.0.0 build/sandbox` 构建开了沙盒的 Pop2（`Pop/Resources/Pop-Sandbox.entitlements`）：名字、进程名和 Bundle ID（`io.github.whrss9527.pop2`）都和 Pop 分开，可以和装着的 Pop 同时存在、分开授权。推到 `claude/app-store*` 分支或手动运行 `.github/workflows/sandbox-check.yml`，会在 runner 上确认它跑在沙盒里、列出启动时被沙盒拦下的操作，并上传 `Pop2` 压缩包，下载到自己的 Mac 上试需要辅助功能的功能。

### 空闲唤醒次数（真机）

同一台 Mac、同一电源模式，分别运行基线和待测提交的 Release 包，每轮只开一个 Pop。安装对应版本的「长按 ⌘Q 退出」和「鼠标滚轮」，开启前者和滚轮反向，打开剪贴板历史。确认辅助功能授权状态，等插件加载和启动任务结束，关掉设置窗口。

每版分别测已授权亮屏、已授权锁屏、未授权亮屏，每轮 10 分钟。亮屏时防止显示器自动休眠，锁屏时仅阻止整机睡眠。可在终端按下面步骤采集，锁屏那轮将 `mode` 改为 `locked`，在 15 秒内按 ⌃⌘Q。未授权亮屏那轮改为 `denied`。

```bash
mode=active
mkdir -p build
log="build/wakeups-$(git rev-parse --short HEAD)-${mode}.txt"
pgrep -x Pop
sudo -v
sleep 15
flags=-di
if [ "$mode" = locked ]; then flags=-i; fi
caffeinate "$flags" sudo -n /usr/bin/powermetrics --samplers tasks -i 600000 -n 1 > "$log"
pgrep -x Pop
```

确认前后 PID 一致，按 PID 读取 Pop 进程的唤醒列，记录原始列名、单位和实际采样时长。若为每秒速率，乘以实际秒数并注明估算；若系统版本未提供进程唤醒计数，用 Instruments 的 System Trace 录制同样的 10 分钟，按 PID 筛选并统计线程唤醒事件。不要用整机唤醒数替代 Pop 进程数据。PR 写明系统、机型、两版提交、权限、屏幕状态和各轮结果。原始日志含其他进程信息，分享前先裁剪。

另外手动核对授权撤回后两个插件停止拦截，重新授权后恢复；锁屏、睡眠或切换用户后再回来，只有随后新复制的内容进入历史。计时器配置和单元测试无法代替真机测量。

### 界面语言

Pop 的开发语言是简体中文，界面文字直接用中文原文作 key；英文翻译在 `Pop/Resources/en.lproj/Localizable.strings`（授权提示在 `InfoPlist.strings`）。系统语言是英文时显示英文界面，是中文时显示中文。

- SwiftUI 的 `Text("中文")`、`Button("中文")` 这类会自动查翻译；其他写在代码里的界面文字用 `String(localized: "中文")`；
- 加了或者改了界面文字，在 `en.lproj/Localizable.strings` 里加一行 `"中文原文" = "English";`，再跑 `scripts/check-localization.py --sync-zh-hans` 更新 `zh-Hans` 那份；
- CI 编译时打开 `SWIFT_EMIT_LOC_STRINGS`，再用 `scripts/check-localization.py` 检查：两种语言的 key 和占位符一致，代码里用到的每一条中文都有英文翻译；缺的 key 会按 `.strings` 的格式列在日志里；
- 单元测试固定用中文界面跑（scheme 的测试语言是 `zh-Hans`）。

### iCloud 同步

- 使用 iCloud 键值存储（`NSUbiquitousKeyValueStore`），Pop 没有服务器，数据存在用户自己的 iCloud 里；
- 需要付费开发者账号签名，`Config/Pop.xcconfig` 默认使用带 iCloud 能力的 `Pop/Resources/Pop.entitlements`；
- 多台 Mac 都改过时以最后一次修改为准；新装的 Mac 第一次同步会直接采用云端配置，不会用默认设置覆盖云端；
- iCloud 的存储标识由 Team ID + Bundle ID 组成，**正式发布后不要再改 Bundle ID**，否则老用户的同步数据会找不到。发布前在 `Config/Pop.xcconfig` 里把 `POP_BUNDLE_ID` 改成你自己的。

### 目录结构

```
Pop/
├── App/        启动入口、模块组装（AppController）、一次唤起的完整流程（PopCoordinator）
├── Core/       纯逻辑：设置模型与持久化、内容识别、各种文字转换、计算器、圆盘/屏幕几何
├── Plugins/    插件协议、分发规则（Router）、内置功能、自定义插件（manifest、运行器、插件文件夹）、插件库
├── AI/         AI 接口（兼容 OpenAI Chat Completions，流式输出）、系统内置的模型、AI 卡片、钥匙串里的 API Key
├── Annotate/   截图标注：标注模型（箭头、方框、文字、马赛克、序号、背景）和标注窗口
├── Clipboard/  剪贴板历史：SQLite 存储、剪贴板监听、历史面板
├── System/     事件拦截（MouseTrigger）、全局快捷键、读取选中内容、粘贴回原 App、权限、通知、保持唤醒、倒计时
├── UI/         浮动面板、圆盘、结果/翻译卡片、「全部功能」列表、菜单栏图标、贴图、暂存架、屏幕标尺
├── Settings/   设置窗口各页面（含拖拽式圆盘编辑器、插件编辑器）
├── Sync/       iCloud 同步
├── Update/     检查更新（GitHub Releases）、下载校验、替换并重新启动
└── Resources/  Info.plist、entitlements、界面翻译（zh-Hans.lproj、en.lproj）
PluginBundles/  插件包：每个文件夹单独编译成一个 .bundle（PopXxx.bundle），要用时从发布页下载装上
PopTests/       单元测试
plugins/        插件库：索引（index.json）和可以一键安装的插件
Config/         xcconfig（签名、Bundle ID）
scripts/        构建、签名、公证和测试脚本（发布流程和 CI 都用它们）
```

### 扩展功能

大多数需求用上面的[自定义插件](guide.zh-CN.md#自定义插件)就能满足，不用改代码。要做内置功能的话，实现 `PopPlugin` 协议（`Pop/Plugins/Plugin.swift`），声明它能处理的内容类型，在 `BuiltinPluginID` 里加一个 ID，再加到 `BuiltinPlugins.make()` 里（老用户升级后会自动装上新的内置功能）：

```swift
struct UppercasePlugin: PopPlugin {
    let info = PluginInfo(id: "uppercase", name: "转大写", symbol: "textformat.size.larger",
                          summary: "把选中的文字转成大写", accepts: [.text], pattern: "[a-z]")

    @MainActor func run(_ content: ClassifiedContent, context: PluginContext) async -> PluginOutcome {
        guard let text = content.text else { return .failure("没有文字") }
        let upper = text.uppercased()
        return .card(ResultCard(title: "转大写", body: upper, copyText: upper, replaceText: upper))
    }
}
```

`PluginOutcome` 可以是结果卡片（`ResultCard` 支持多行结果、图片、颜色色块和自定义按钮）、交给翻译卡片、直接替换原文、轻提示，或者打开剪贴板历史、「全部功能」列表。

之后计划支持的方向：带界面的网页插件。

### 插件包

Pop 的功能正在一步步搬进插件包：每个插件包单独编译成一个 `.bundle`，不随 Pop 一起下载，用户在「设置 → 功能 → 插件」里装上时才从这个版本的发布页下载，卸载时连同它的偏好一起删掉。Pop 自带的只留最常用的几样（翻译、搜索、词典、剪贴板……）。

- **代码**：`PluginBundles/<文件夹>/`，开头 `@testable import Pop`，直接用 Pop 里的类型。入口是一个实现了 `PopPluginBundle`（`Pop/Plugins/PluginBundles.swift`）的类，用 `@objc(PopXxxEntry)` 起一个固定的名字：`makePlugins()` 返回它提供的功能；`didLoad(_:)` 里注册要挂进 Pop 的东西（录屏时不录的窗口、CI 截图的演示步骤）；`willUninstall()` 里关掉开着的窗口。Pop 的代码不直接引用插件包里的类型。
- **工程**：`project.yml` 里加一个 `templates: [PopPlugin]` 的 target，名字是 Pop + 文件夹名，设好 `POP_PLUGIN_ID`（插件包 ID）和 `POP_PLUGIN_ENTRY`（入口类的名字），加进 scheme；`PopTests` 的 sources 里也加上这个文件夹，单元测试直接测插件包的代码，`PopTests/TestCatalog.swift` 的 `bundles` 里加上入口类。
- **目录**：`Pop/Plugins/PluginCatalog.swift` 里加一项：插件包 ID、文件名、名称和说明、提供哪些功能、卸载时要删的偏好。设置页按它列出没装的插件包；老用户升级时，搬进插件包的功能里在用的会自动装上（`AppSettings.adoptPluginBundles`）。
- **构建**：插件包和 Pop 必须是同一次构建出来的（Swift 没有稳定的模块接口）：`scripts/build-app.sh` 把「版本号+提交」写进 Pop 和插件包的 `PopBuildID`，插件包放在 Pop.app 旁边，用同一张证书签名。为了让插件包找得到 Pop 里的符号，Pop 在 Release 下也打开 testability，只去掉局部符号。
- **发布**：`scripts/package-plugins.sh` 把每个插件包打成 `plugin-<ID>.zip`，写出插件包列表 `plugins-<版本号>.json`（文件名、SHA-256、大小、构建标识），发布流程把它们和 Pop 一起传到这个版本的发布页，Developer ID 签名时一起公证。
- **装上**：Pop 下载插件包列表和压缩包，核对 SHA-256、构建标识和签名（Pop 是用证书签的话，插件包必须是同一张证书签的），解压到 `~/Library/Application Support/Pop/PluginBundles`，当场装载，不用重启。Pop 更新后，装着的插件包会自动换成新版本对应的。
- **本机试**：在 Xcode 里运行时插件包在 Pop.app 旁边，设置环境变量 `POP_PLUGIN_DIR` 指向那个文件夹就会一起装载；`POP_PLUGIN_SOURCE` 指向放着 `package-plugins.sh` 输出的文件夹，可以把它当作发布页，走一遍下载安装。CI 的启动测试两样都测。
- **单独发布**：插件包也可以不跟着 Pop 发版。插件包文件夹里放一个 `plugin.json`（`id`、`version`，名字和介绍的 `zh-Hans`、`en`，`symbol`、`category`、`functions`，卸载时要删的 `defaultsKeys`、`keychainAccounts`、`dataFolders`），打包时写进插件包列表，Pop 里没写的插件包照它列出来；界面文字放在它自己的 `en.lproj/Localizable.strings` 里（代码里用 `bundle:` 查自己的翻译，`check-localization.py` 也按它检查），功能 ID 用自己的常量，不往 `PluginCatalog` 里加。合并进 main 以后 Plugins 工作流（`scripts/publish-plugins.sh`）在最新正式版的标签上放进这些插件包的代码重新构建（构建标识和正式版一样），用发布出去的那个 Pop 装载、自己装一次，再传到那个版本的发布页、合进插件包列表；PR 里只检查不上传。改了已经发布的插件包，把 `version` 往上加才会再发布：装着旧版本的 Pop 在后台下载新的，下次打开时生效。Pop 打开设置时会重新读插件包列表，启动时超过 6 小时也会读，读到的存一份在本机。单独发布的插件包只能用最新正式版里已经有的 Pop 代码；下一个 Pop 版本发布时，它们跟着一起重新构建。

### 发布新版本

改动先累积到 `CHANGELOG.md` 顶部的 `## 未发布`。开始新一轮改动时，把 `project.yml` 的 `MARKETING_VERSION` 设成下一个稳定版版本号。每次推到 main 且完整 CI 通过后，自动发布 `<版本>-beta.<CI 运行序号>` 测试版；新安装默认只接收稳定版。

准备发稳定版时，将顶部未发布章节改成对应版本号和日期，必须与 `MARKETING_VERSION` 一致。按上海时区每个工作日最多发布一个稳定版；当天额度已用完或逢周末时，工作日定时 CI 会重新检查。手动发行和草稿恢复同样遵守额度。恢复保留原完整源码SHA和标签，并要求该源码四项main原生CI通过；完整App/插件清单、构建标识、大小和本地/远端摘要全部核对后才公开。DMG 用于手动拖拽安装，从公证后的 ZIP 制作并单独签名、公证；两种安装包的 App 内容必须一致。SHA256SUMS.txt 同时记录 ZIP 和 DMG，应用内更新继续下载 ZIP，插件索引保留独立更新协议。说明里还会列出相对上一个稳定版改动的插件包及版本。

只改插件包仍走 Plugins 工作流，在最新稳定版标签上构建，无需发布新的 Pop 稳定版。手动发布测试版：

```bash
make release VERSION=0.69.0-beta.1 BETA=1
```

- 完整App发行工作流不覆盖公开发行，勾选 `overwrite` 也不会改写公开附件。未完成草稿按记录的受验证源码恢复；缺少精确源码、标签漂移或存在清单外附件时停止。独立插件更新仍走 Plugins 工作流；
- `CFBundleShortVersionString` 取你填的版本号，`CFBundleVersion` 自动取 Git 提交数；
- 比较新旧时按数字逐段比较，同一个版本号带 `-beta.1` 之类后缀的比不带的旧。

### 签名与公证

公开的正式版和测试版必须使用 Developer ID Application 证书，并通过苹果公证。发布流程检查凭据、证书身份和 Accepted 结果，再解压最终安装包验证所有架构的签名、公证票据与 Gatekeeper。任何一步缺项或失败都会停止，不创建发行标签。凭据配置在仓库的 Settings → Secrets and variables → Actions 中。

| 签名方式 | 需要什么 | 一键更新后的辅助功能授权 | 第一次打开 |
| --- | --- | --- | --- |
| 本地签名（本地构建、CI 默认） | 什么都不用 | 每次更新都要重新授权 | 本地测试 |
| 自签名证书（本地测试、CI 自测） | 用 `make signing-certificate` 生成一张 | 保留 | 本地测试 |
| Developer ID + 公证（公开发行） | 付费开发者账号 | 保留 | 双击就能打开 |

**自签名证书**（免费）：

```bash
make signing-certificate    # 即 scripts/create-signing-certificate.sh，文件放在 ~/.pop-signing
```

本地测试时按脚本最后打印的提示导入证书，再设置 `CODESIGN_IDENTITY` 构建；自签名证书不用于公开发行。**请备份证书**：用证书签名的 Pop 只接受同一张证书签名的更新，证书丢了只能换一张新的，已经安装的 Pop 就得手动下载一次新版本，并重新授权一次。

**Developer ID**：在「钥匙串访问」里把「Developer ID Application: …」证书连同私钥导出成 .p12，`base64 -i 证书.p12 | pbcopy` 后填进 `MACOS_CERTIFICATE_P12`，导出时设的密码填进 `MACOS_CERTIFICATE_PASSWORD`。再配上下面任意一组公证凭据，发布流程会自动提交苹果公证并钉上票据：

| Secrets | 说明 |
| --- | --- |
| `NOTARY_KEY_P8`、`NOTARY_KEY_ID`、`NOTARY_ISSUER_ID` | App Store Connect API 密钥：.p8 文件的内容（或者它的 base64）、密钥 ID、Issuer ID（个人密钥不填） |
| `NOTARY_APPLE_ID`、`NOTARY_PASSWORD`、`NOTARY_TEAM_ID` | Apple ID、App 专用密码（在 appleid.apple.com 生成）、Team ID |

从本地签名换成证书签名后，第一次更新仍然需要重新授权一次辅助功能，之后就不用了。

在 Actions 的 Release 工作流勾选 `dry_run` 可以运行同样的签名、公证和最终包验收，只保存七天的 artifact，不创建标签或 Release。正常稳定版配额仍然生效；如果被配额跳过，不能视为签名验收通过。签名测试可勾选 `prerelease` 并使用独立测试版本号，例如 `0.70.1-beta.signing.1`，不会进入公开更新渠道。

### 插件启动

`PluginBundles.loadInstalled()` 是异步入口。签名检查在后台队列执行，代码装载和注册仍在主线程，各个插件之间处理已经排队的主线程任务；并发启动请求等待同一任务。`AppDelegate` 等装载完成后才组装 `AppController`，期间收到的 URL 和重新打开请求保留到控制器就绪。快捷指令也等待同一入口后再读取功能列表。构建号和签名仍须通过验证，启动与截图检查保留两秒响应门槛。

## 启动停顿诊断

`launch-smoke.sh` 保留原先首次启动与下载安装的 2 秒主线程门槛。`build/startup-diagnostics` 保存各自原始 HangLog、完整 Pop 系统日志、源码 SHA、系统/架构和 App 签名信息，CI 与签名发行流程即使失败也上传 artifact。日志命令超时或失败会记在 metadata 中，不能把不完整证据当通过。

测试额外设置 `POP_STARTUP_TRACE=1`，以单调时钟记录每个插件的装载、目录状态统计、控制器初始化及启动阶段；正常使用不启用。若首次启动门槛失败，原结果仍失败，再单独启动一次诊断：收到半秒 stall 信号时以 utility 优先级采样，一次一个、最多三次，整个观察窗口 12 秒。原始与诊断 HangLog、启动时间及采样 PID 分开保存。采样接入会影响时序，因此这次诊断不能用于重判首次门槛，也不能凭一次通过认定瓶颈已修复。

启动验收在每次受控启动后记录唯一活跃 PID，以系统日志 JSON 的 `processID` 只选取该次进程的事件。读取回看十分钟日志，不以 shell 秒级墙钟作为下界，避免漏掉时间戳略早的真实安装事件；其他进程的旧记录不能使断言通过。采集失败或未知 PID 字段不会交出可用于成功断言的部分记录。诊断 artifact 保留 PID 清单、按 PID 筛选的原始 JSON 与可读日志；捕获 PID 前崩溃时的未归属回看只用于诊断，metadata 明确标记。安装、装载、磁盘及原两秒门槛保持。

### 表情首开渲染的受控测量

手动 `Emoji rendering measurements` 工作流在macOS26只构建一次App，在同一runner上轮换基线、无退场窗口和旧玻璃材质三种条件。每种外观三轮轮换次序，每个条件单独启动新进程。只有同时设置`POP_DEMO=1`和`POP_RENDER_PROBE=1`才进入“白噪音→表情和符号”专用演示；普通启动和完整截图CI不受实验开关影响。这一窄场景没有完整演示此前的GPU/资源历史，未复现不能证明根因已消除。

附件保留精确源码/程序摘要、OS/Xcode、条件/次序/PID、原始演示与HangLog、窗口事件和结果。所有用于比较的测量均不采样；每种超过2秒的条件最多另启动一次诊断，串行采集最多三个1秒sample，不替换原测量。缺步骤、窗口行为不符、进程异常和超时均使采集失败。采集任务成功仅表示数据齐全，普通CI继续保留2秒门槛和原发行依赖。

诊断另支持`--workload full-prefix --cycles 1`及同名工作流参数。沿原演示执行到emojiSymbols，使用原light6/dark2与quick-step倍数，严格核验保留的main19b/run38807294110参考中的123个前缀标记。这轮不做原截图脚本的图片读回，因此不冒充完全相同的截图门禁。每进程最多900秒；比较不采样，只有原超限测量才安排独立有界采样。默认六条件只验证实验协议，不证明产品修复；可预定1–3轮。普通演示与发行门槛保持原行为。

测量工作流的`observer`负载使用原截图驱动、LaunchServices open、baseline产品渲染及已验证完整前缀。图片读回/并行采样的四条件各跑light和dark，保留原quick-step/6倍/2倍时间表。开关需明确POP_OBSERVER_PROBE和临时托管runner；普通CI仍默认截图/采样及两秒门槛。采集器记录原驱动退出码，只在完整原始日志确实超限时把性能失败作为完成的数据保留；前缀缺失、图片条件不符或退出码矛盾均拒绝完成。原截图、日志和采样全部保留。本轮固定一轮四条件，不预设因果结论。

测量工作流新增`material`负载，复用原截图驱动及完整前缀；读回固定开启、采样固定关闭，以baseline→legacy-glass→legacy-glass→baseline四条件各跑light/dark。只切换已有托管诊断材质标记，普通CI默认不变。所有图片、前缀及原门禁退出仍需一致；每条件一个新进程、同一构建和runner，交错顺序不等于已消除所有共享缓存影响。采集成功不是性能通过，不凭少量未复现关闭父事项。精确2.000秒与原截图门禁一样算失败。


`workload=ghost` 沿原LaunchServices/完整前缀/图片读回负载，关闭并行采样，按baseline/no-ghost/no-ghost/baseline采集light/dark。只使用既有专用演示变体，不改产品默认；no-ghost日志必须完全没有ghostCreated。保留每次原门禁退出，采集完成不代表修复。
