# Rime 架构

## 1. 构建对象

本仓库构建的是一个**定制前端 + 包内默认数据**，不是 librime fork：

- 固定上游 Squirrel 提交 `0cd71a6130a5866b0ae6ba0494929ebdc8211194`。
- 上游的 librime、Lua、Sparkle 等使用该提交下载的预编译二进制。
- 本仓库只维护前端 patch、语音桥、云候选插件、安装器辅助程序和发布默认数据。

构建链：

```text
build_squirrel.sh
├─ 反向撤销/重新应用 native/squirrel/*.patch
├─ build_voice.sh          → RimeVoice.app + libRimeVoiceBridge.dylib
├─ build_cloud_plugin.sh   → librime-cloud-pinyin.dylib
├─ xcodebuild              → Squirrel.app（arm64 + x86_64）
├─ LocalBuild.plist        → 源码提交、依赖版本、功能标记
└─ package_squirrel.sh
   ├─ build_source_recovery.sh
   ├─ prepare_release_data.sh
   ├─ sign_squirrel_app.py
   ├─ pkgbuild/productbuild
   └─ notarize_squirrel.sh → dist/Squirrel-<version>.pkg
```

`package_squirrel.sh` 可以单独重跑，但前提是 `.build/squirrel` 里已有上游 checkout、构建件和打包组件；它仍会重新签名、打包和公证。

## 2. 三层发布数据

打包不读取 `~/Library/Rime`。`prepare_release_data.sh` 是唯一合同：

1. 上游固定提交的 plum preset（提供基础方案、OpenCC、语言数据）。
2. `distribution/data/` 公共资源快照（白霜、五笔、明月等公开词库/方案；来源与授权见 `distribution/README.md`）。
3. 仓库根部的项目配置与 Lua：`default.custom.yaml`、`squirrel.custom.yaml`、`wubi86.custom.yaml`、`rime_frost.custom.yaml`、`luna_pinyin_simp.custom.yaml`、`wubi86_pinyin.schema.yaml`、`lua/wubi_pinyin_router.lua`、`lua/slash_literal.lua`。

随后写入空的 `custom_phrase.txt` 模板、`VoiceDefaults.plist`、许可文件；用 `rime_deployer --build` 预编译；删除 `installation.yaml`/`user.yaml`；拒绝 symlink、`*.userdb`、`mixed_user_dictionary.json` 和私有偏好进入发布资源。

`distribution/data` 是冻结快照，不是实时白霜更新；固化日期、来源和授权见 `distribution/README.md`。更新公共词库需要单独审查体积、来源和授权。

## 3. 运行时层级

```text
Squirrel.app/Contents/SharedSupport     包内默认配置、公共词库、build/
        ↓ 被同名文件覆盖
~/Library/Rime                           用户 YAML/Lua、个人 custom_phrase、学习 userdb、sync/
        ↓ 由应用管理
OSS 加密 bundle                          固定词条、别名、热词、Rime sync 快照
```

- 新电脑只需要安装 PKG；包内默认值已经包含五笔、拼音、白霜、云候选和语音组件。
- 个人词条和热词由“用户词典”窗口和 OSS 同步管理；`mixed_user_dictionary.json`、`*.userdb`、`installation.yaml` 属于本机/用户数据，不进仓库和安装包。
- 旧机器如果还有 `~/Library/Rime/*.custom.yaml` 或 `custom_phrase.txt` 软链，会覆盖包内默认值；迁移方式是备份并移除软链（`custom_phrase.txt` 转为普通文件），再用当前 App 的 `rime_deployer --build` 重新部署。**不要在生产机器重新建立软链。**
- 仓库根 `custom_phrase.txt` 仍被 Git 跟踪，仅作为个人备份；它不是新机器的部署源，也不进入 PKG。

## 4. 原生组件

### Squirrel 前端

权威改动是 `native/squirrel/*.patch`，按以下顺序应用：

1. `cloud-badge.patch`：云候选角标和 `_refresh_ui` 协议。
2. `voice-input.patch`：语音菜单/设置/桥接入口、快捷键和输入控制器集成。
3. `pkg-only-updates.patch`：关闭 Sparkle，保留定制 PKG 更新。
4. `release-safety.patch`：安装/输入源恢复和发布安全约束。
5. `slash-commands.patch`：`/fh`、`/gif`、非激活面板和直接 ASCII 触发。
6. `single-ascii-input-source.patch`：移除 `ComponentInputModeDict`，只保留一个 `TISTypeKeyboardInputMethodWithoutModes`、可选中的鼠须管输入源；保留 `tsInputMethodIconFileKey`，设置 `TISIntendedLanguage=zh-Hans` 让它归入简体中文并以“鼠须管”显示；`tsInputMethodCharacterRepertoireKey` 必须包含 `Latn`（只有 Hans/Hant 时 macOS 仍把单源判为 `IsASCIICapable=false`，密码框会继续切到 U.S.）。安全输入期间强制 ASCII，结束后恢复原中/英状态。

补丁只触达上游的 `resources/Info.plist`、`sources/InputSource.swift`、`sources/Main.swift`、`sources/SquirrelApplicationDelegate.swift`、`sources/SquirrelInputController.swift`、`sources/SquirrelPanel.swift` 等少量文件。不要复制整份上游源文件进仓库。新增补丁应放在末尾，构建脚本按相反顺序反向撤销。

### RimeVoiceBridge / RimeVoice

`native/voice/*.swift` 编译成两个产物：

- `RimeVoice.app/Contents/MacOS/RimeVoice`：麦克风采集、Apple SpeechAnalyzer、豆包 WSS 二遍识别和音频播放测试。
- `libRimeVoiceBridge.dylib`：语音 UI/控制、共享词典、豆包词库导入/推送 UI、符号/GIF 面板、OSS 同步 UI 和状态机。

桥接库被注入 Squirrel.app；语音 helper 以独立进程运行。豆包凭证通过父子进程管道传递，不放在命令行参数、YAML 或日志里。

### 云候选

`native/cloud_pinyin/cloud_pinyin.mm` + `core.h`：轮询搜狗/Google/百度，做去重、交错排序、TTL/LRU 缓存和候选角标；前端只通过 `_refresh_ui` 刷新。具体数据和开关见 [cloud-pinyin](cloud-pinyin.md)。

### 安装与豆包 helper

- `native/installer/SourceRecovery.swift` 等 Installer 退出后恢复已启用的鼠须管。旧版 `.Hans`/`.Hant` 记录在备份后合并为单一父源。只有 TIS 缺少鼠须管，或仍注册着旧模式时，才重新注册。升级前选中鼠须管的用户会恢复到鼠须管。若要重建已连接旧进程的输入会话，助手只会借用同时满足两项条件的 ASCII 键盘布局：用户的 `AppleEnabledInputSources` 中有这条布局，且 TIS 当前可选。没有符合条件的布局时，正在运行的鼠须管继续服务，IMK 下次启动时加载新版本。替换后菜单若暂时显示旧项，可在下次登录后复查。
- 单源前端在 `SquirrelInputController` 中用 `SecureInputPolicy`（`InputSource.swift`）跟踪安全输入：`IsSecureEventInputEnabled()` 只是会话级标志，所以再读 `kCGSSessionSecureInputPID`；所有者是非活跃、且不是当前客户端的普通 App 时视为别处泄漏，不影响当前输入；所有者未知/辅助进程/活跃 App/客户端自身时视为密码上下文。进入密码等安全输入时临时 `ascii_mode=true`，退出后恢复用户原来的中/英状态；这样系统始终看到 Squirrel 本身就是 ASCII-capable 输入源，不会切到 U.S.。父源 `tsInputMethodCharacterRepertoireKey` 必须包含 `Latn`，否则 TIS 仍报告 `IsASCIICapable=false`，系统设置也不允许删除最后一个拉丁键盘。安全输入期间同时关闭符号/GIF 面板、取消进行中的听写、禁用语音快捷键和直接文本注入，避免非 ASCII 内容进入密码框；新 Rime session 会重新应用 ASCII 覆盖。注意：Chromium/Electron（Chrome、1Password）在密码框里调用的是 `TISCopyCurrentASCIICapableKeyboardLayoutInputSource`，这个 API 按定义只返回键盘布局、不返回输入法；因此 `Latn` 声明只能阻止系统按“当前源不能输入 ASCII”切走，不能阻止 App 主动把文档钉到 ABC 键盘布局。
- 锁屏/登录界面由 loginwindow 管理，不加载第三方输入法，会把会话切到 U.S./ABC，解锁后 macOS 不一定切回。`InputSourceRestorer`（`InputSource.swift`，在 `Main.swift` 启动）监听 TIS 选中变化和 `com.apple.screenIsLocked`/`com.apple.screenIsUnlocked`：锁屏前 2 秒以外最后一次选中的是鼠须管、解锁后当前不是鼠须管时，重新选中鼠须管（最多检查 4 次）；锁屏前用户自己选了其他源则不动。功能标记 `LockScreenSourceRestore=true`。
- 同一个 `InputSourceRestorer` 处理 App 强制 ASCII 的情况：切换发生时若安全输入开启、且所有者就是刚获得焦点的 App（1Password/Chromium 密码框的典型行为），记录这次切换；之后用 App 激活通知加 1 秒定时器（仅在待恢复期间）检查 `IsSecureEventInputEnabled()` 和 `kCGSSessionSecureInputPID`——安全输入结束、所有者退出、或所有者不再是前台 App 时重新选中鼠须管。所有者仍在前台（密码框还在用）时不抢；连续快速回切 3 次后放弃，避免和 App 拉锯。安全输入是会话级标志，后台 App 泄漏它不会阻止恢复，`SecureInputPolicy` 也不会因此把其他 App 强制成英文。功能标记 `SecureInputSourceRestore=true`。
- 第一次用单源包覆盖旧 1.x 时，偏好数组会立即迁移为父源；TIS 的旧 Hans/Hant 注册可能缓存到下次登录。菜单栏若仍显示旧项或空白，按 `TextInputMenuAgent` 显示缓存处理，不影响实际输入和密码输入。
- `native/installer/InputSourceCleanup.swift`：用户主动运行的输入源清理工具。默认只在 ABC 仍启用时删除 U.S.（ABC 作为保留的拉丁布局，锁屏和升级刷新都用它）；`--all-non-rime` 才会清理豆包/SCIM 等其他非 Rime 源。以 `AppleEnabledInputSources` 和 `AppleEnabledThirdPartyInputSources` 为准删除目标；先备份，TIS 无效果时回退到同一偏好记录写入并验证。改写选中记录时，单源鼠须管必须写成 `{Bundle ID, InputSourceKind: Keyboard Input Method}`，不能写成 `Input Mode` 记录。macOS 26 上 `TISDisableInputSource` 对内置键盘布局/输入模式可能返回 `noErr` 但不生效；第三方父输入法（如豆包）仍可通过 TIS disable。验收以偏好数组和系统设置列表为准，不能只看 API 返回值。`SingleInputSource=true` 的 v4 构建中鼠须管自身是 ASCII-capable，可阻止系统因“当前源不能输入 ASCII”而切走；但 Chromium/Electron（Chrome、1Password）会在密码框主动指定 ASCII 键盘布局，仍会切到 ABC，由前端 `SecureInputSourceRestore` 在离开密码框后恢复。macOS 的锁屏/登录界面使用系统内置拉丁布局，System Settings 也可能要求保留一个拉丁键盘布局。要强制删除 U.S. 用 `InputSourceCleanup --all-non-rime`，注销后复查是否回填。旧版多模式构建仍需至少一个拉丁底座（推荐 U.S.），否则无法输入密码。无法确认构建类型时保留 U.S.。
- `native/doubao-dictionary/doubao_push.cpp`：独立编译、ad-hoc 签名、带引擎 SHA-256 校验的外部 helper，写入豆包本地 `usr.dat`；不进入 App/PKG。构建 `tools/build_doubao_push.sh`。
- `native/signing/create_installer_csr.swift`：一次性的 Installer 证书 CSR 工具，不属于构建路径；见 [signing](signing.md)。

### 符号目录

`distribution/data/symbols.yaml` 是 `/fh` 字形来源；`tools/generate_symbol_catalog.py` 生成 `native/voice/SlashSymbolData.swift`（158 条、非 ASCII、分类/拼音/hex 搜索）。生成文件不要手改，`test_slash_palette.sh` 会跑 `--check`。

## 5. 数据流和安全边界

| 功能 | 输入 | 外发 | 本机状态 |
|---|---|---|---|
| 云候选 | 用户键入选中的拼音 | 搜狗/Google/百度 HTTPS | 进程内缓存；不持久化正文 |
| Apple 语音 | 麦克风音频 | 不上传 | helper 内存；结果写回当前输入框 |
| 豆包 ASR | 麦克风音频 | 固定 `wss://openspeech.bytedance.com/...` | Keychain 凭证；热词仅随本次请求发送 |
| 豆包重写 | 本轮识别文本 | 火山方舟/Ark HTTPS | 独立 Keychain 凭证；结果只在黑条预览 |
| 豆包词库导入 | Mac 豆包本地侧词库 | 不上传 | 只读合成预览；不写真实文件 |
| 豆包词库推送 | 选中的固定短语 | 经豆包账号上传 | helper 备份/原子替换 `usr.dat` |
| GIF | 搜索 query / 选中 GIF | Giphy/Tenor/自定义 HTTPS | 缓存 7 天/100MB；复制到系统剪贴板 |
| OSS 同步 | 固定词条/别名/热词/userdb 快照 | 阿里云 OSS `shurufa/` | AES-GCM bundle；Keychain AK/SK |

Keychain service：

- 豆包语音：`im.rime.inputmethod.Squirrel.DoubaoSpeech`
- 豆包重写：见 `VoiceRewritePreferences`
- GIF：`im.rime.inputmethod.Squirrel.GIFSearch`
- OSS：`im.rime.inputmethod.Squirrel.RimeSync`

安全不变量：

- 不把 Keychain、`release.json`、个人词条、学习库、机器身份或签名私钥写进仓库、安装包、日志和聊天。
- 云候选、豆包 ASR、重写、GIF 和 OSS 都是明确的数据外发路径；任何隐私/网络逻辑改动都要在 `security` 相关评审和人工验收中说明。
- 已知仍需关注的风险：安全输入（Secure Event Input）已做 ASCII 强制与恢复，但仍需在密码框/锁屏验收语音、云候选和 GIF 面板不会注入非 ASCII；云服务重定向域名限制、上游 plum 资源的可复现性、发布脚本中的断言式校验。改动这些区域前先核对代码和测试，不要仅凭旧审计文档的结论。

## 6. 功能标记

`build_squirrel.sh` 和 `package_squirrel.sh` 把以下信息写入 `Contents/Resources/LocalBuild.plist`，用于检查安装版本的功能。

- `UpstreamCommit`、`BuiltAtUTC`、`Architectures`、`LibrimeVersion`
- `CloudPinyinVersion=10`、`CloudHistoryEditorVersion=3`、`CloudBadgeUI=true`、`WubiMixedFifthCode=true`
- `VoiceInputVersion=22`、`VoiceFocusResume`、`SharedUserDictionary`、`MixedTextSpacing`、`GlobalDictation`、`DoubaoSpeechTwoPass`
- `SlashPaletteVersion=1`、`SlashPaletteNonactivating=true`、`SlashSymbolCount=158`、`GIFSearchVersion=1`、`GIFClipboardNoAutoPaste=true`
- `RimeSyncVersion=2`、`RimeSyncPreservesSessionState=true`、`RimeSyncProvider=AliyunOSSv1`、`RimeSyncAuto=true`、`RimeSyncUserDB=RimeSyncSnapshots`
- 安装策略：`NoForcedLogout=true`、`InstallerPreservesNativeSwitching=true`、`ParentSourceRecoveryVersion=4`、`RestoresOnlySameInputSource=true`、`SingleInputSource=true`、`ASCIIInputSource=true`、`SecureInputOwnerScoped=true`（安全输入仅按所有者作用于密码上下文）、`LockScreenSourceRestore=true`（解锁后恢复锁屏前的鼠须管）、`SecureInputSourceRestore=true`（安全输入强制 ASCII 且所有者离开前台后恢复鼠须管）等
- `InstallerPreservesEnabledInputSources=true` 标记安装包按用户已启用的布局恢复输入会话。

新增/删除功能时，同时更新 `build_squirrel.sh`、README 的当前状态、本文件或对应功能文档；否则下一位维护者会被版本号误导。
