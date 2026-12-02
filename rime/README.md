# 鼠须管定制版（Rime / Squirrel）

这是本仓库维护的 macOS 鼠须管构建：固定上游 Squirrel，加自己的前端补丁、语音桥、云候选、符号/GIF 面板和加密词库同步。所有可分发默认值都进入安装包，部署机不再依赖 dotfiles 软链。

## 当前状态

- **升级保留输入源列表**（`InstallerPreservesEnabledInputSources=true`）：本机仅启用鼠须管时，升级会保留正在运行的输入法进程，新版本在进程下次启动时生效。安装后的会话刷新只使用已启用的键盘布局。
- **`20261114.173828`（未公证，暂勿分发）**：新增 `SecureInputSourceRestore=true`。1Password/Chromium 密码框强制 ABC 后，`InputSourceRestorer` 记录安全输入所有者，在所有者离开前台、退出或安全输入结束时恢复鼠须管；所有者仍在前台时不抢，连续快速回切 3 次后放弃。原 `LockScreenSourceRestorer` 并入同一类，锁屏恢复行为不变。离线测试与包内默认值检查通过；`squirrel-notary` Keychain 凭证缺失，公证未完成。
- 最新正式公证发布：`Squirrel-20261112.041237.pkg`，SHA-256 `9f00d1b6fc5bc2fdf6f30e5a27d3eeae5e91d759bd68536bf54184e2c7e24be1`；公证 `1a6636db-cf74-4185-a3b8-d7267c1a7d84`。这是 v4 单源 ASCII-capable 构建（`ParentSourceRecoveryVersion=4`、`SingleInputSource=true`、`ASCIIInputSource=true`、父源 repertoire 含 `Latn`），已通过签名/公证/`spctl`、发布默认值测试和本机 TIS 检查（`IsASCIICapable=true`，出现在 `TISCreateASCIICapableInputSourceList`）**；1Password/密码框和菜单栏仍需人工确认**。
- jdmbp14：已升级至正式公证版 `20261102.104621`（2026-11-04）；签名、关键文件哈希和 `RimeSyncPreservesSessionState=true` 核对通过，真实桌面状态保持仍待使用验收。
- jdmbp16：已升级到 `20261109.110533`（`ParentSourceRecoveryVersion=3`、`RestoresOnlySameInputSource=true`），Developer ID 签名但**未公证**（当时 `squirrel-notary` profile 缺失）。系统设置为 ABC/豆包/鼠须管三个源，实际输入为鼠须管；安装后菜单栏输入法图标空白、菜单列表只显示 ABC/豆包且无选中项，但系统设置列表和实际输入正常，判定为 `TextInputMenuAgent` 显示缓存，功能不受影响，下次登录/重启复查。待升级 v4。
- Mac mini：已安装 `20261112.041237`（v4 单源，`IsASCIICapable=true`）；旧 `.Hans`/`.Hant` 偏好已迁移为单一父源，当前选中 U.S.，鼠须管可选。v4 的 `Latn` repertoire 是关键：只有 Hans/Hant 时 TIS 仍报 `IsASCIICapable=false`，1Password 会切到 U.S.，系统设置也不允许删除最后一个拉丁键盘。先在 1Password/密码框确认不再切换，再决定是否删除 U.S.。备份在 `~/Library/Application Support/Squirrel/InputSourceBackups/`。
- 自动切 ABC 已定位并修复：旧 `SourceRecovery` 在升级时 disable 父输入源且不恢复选中；v3 改为不 disable、只在升级前就是 Squirrel 时恢复同一源。v4 进一步移除 `ComponentInputModeDict`，鼠须管本身成为 ASCII-capable 单源，并在安全输入期间临时切 ASCII、取消听写/关闭符号面板、结束后恢复原状态。`InputSourceCleanup` 默认删除 ABC，保留其他源。
- **1Password/Chromium 密码框强制 ABC（2026-11-15 实锤）**：1Password 进程会写入 `com.apple.HIToolbox` 输入源偏好，约 10 ms 后系统切到 `com.apple.keylayout.ABC`（日志 `secure=true owner=com.1password.1password`）。原因是 Electron/Chromium 调用 `TISCopyCurrentASCIICapableKeyboardLayoutInputSource`，该 API 只返回键盘布局、不返回输入法，所以父源声明 `Latn`/ASCII 无法阻止。新前端加 `SecureInputSourceRestore=true`：记录安全输入所有者，在其离开前台、退出或安全输入结束后自动切回鼠须管；所有者仍在前台密码框内时不抢，连续快速回切 3 次后放弃，避免和 App 拉锯。
- Mac mini 与 jdmbp16 的 Keychain 保存、真实个人词库/Rime userdb 跨机合并仍需人工验收。
- **当前推荐安装包：`Squirrel-20261113.025934.pkg`**（已公证 `5bed99d1-44cf-4f7a-a2bf-1f876f82f05d`）：刷新会话时优先经 ABC（其次 U.S.）切回鼠须管，`InputSourceCleanup` 默认改为保留 ABC、删除 U.S.；Mac mini 已改为 ABC + 鼠须管。`025153` 在 Mac mini 验证：装完不注销可直接打字，日志可见一次 U.S.→鼠须管 的切换（约 0.5 秒）。`025153`（已公证 `6f7d3e40-47c0-4283-b8ff-d46226b0082e`）：在 `021416` 基础上，升级恢复结束旧进程后经 U.S. 再选回鼠须管，重建各 App 的输入会话（`021416` 在 Mac mini 上装完连英文都打不了，锁屏解锁后恢复）。`021416`（已公证 `e129c40e-bbba-44f0-9d5e-897e4de127e4`）：包含 `073214` 的升级修复（不重复注册、选中前结束旧进程，jdmbp14 验证升级后无需注销即可输入），并新增解锁后恢复锁屏前的鼠须管（`LockScreenSourceRestore=true`）和输入源切换诊断日志（`log show --predicate 'subsystem == "im.rime.inputmethod.Squirrel"'`）。已知限制：会话内覆盖安装后系统输入法菜单不列输入源，退出登录后恢复。
- 最新正式公证构建：`Squirrel-20261112.064625.pkg`，SHA-256 `39c62c99eceb562ecc95f54dd40cb99e2136c9d0e83970f3a3cb69381f8a61a6`；公证 `bedb0816-24b1-458d-9d03-ff05b3a8ed9a`，`spctl` accepted。相对 v4：安全输入按 `kCGSSessionSecureInputPID` 所有者作用域（`SecureInputOwnerScoped=true`），`InputSourceCleanup` 不再给单源写不存在的 `Input Mode` 选中记录；Info.plist TIS 键与 `044702` 相同。Mac mini 已从 `041237` 原地升级（升级前在鼠须管）：**未注销**，`verify_input_source.sh` 全部 PASS（单源、可选、`ascii=true`、语言已变为 `zh-Hans`、升级后仍选中鼠须管）。但 Mac mini 菜单下拉为空、系统设置只列 U.S.；**jdmbp14 纯 v4→v4 原地升级失败**（菜单无鼠须管、无法输入、落到 ABC），`killall Squirrel` 后重新选中即可输入，说明是升级流程留下了绑定旧状态的进程。`Squirrel-20261112.073214.pkg`（已公证 `fb8877f5-b828-4a61-9dc1-ad8d974114d7`，SHA-256 `f575d0256f65e0c169240eed668f50316d8d82d728cc3cdcb6a0f37a6b641679`）改为上游式恢复：已注册时不再重复 `TISRegisterInputSource`、不再 `open -g`，选中前结束旧进程。待 jdmbp14 注销恢复后装此包验收（不注销能否直接打字、菜单是否保留）；验收前不要给其他机器装。审查结论见 [input-source-review](docs/input-source-review.md) 第 0 节。
- 工作树可能领先于已安装版本。排查时先读 `/Library/Input Methods/Squirrel.app/Contents/Resources/LocalBuild.plist`，不要只信文档里的包号

## 快速命令

```sh
# 主离线回归（含语音、词典、符号/GIF、OSS 同步、云插件核心、Doubao 状态解码、输入源恢复/清理）
bash rime/tools/test_voice_preferences.sh

# 只验证符号目录与 Rime 配置
bash rime/tools/test_slash_palette.sh
python3 rime/tests/verify_slash.py "/Library/Input Methods/Squirrel.app"

# 完整构建、签名、公证和打包（需要 Xcode 26、证书、notary profile）
bash rime/tools/build_squirrel.sh

# 已有构建件时只重新打包
bash rime/tools/package_squirrel.sh

# 本机安装（会备份 Squirrel.app 和 ~/Library/Rime）
bash rime/tools/install_squirrel.sh

# 只读检查已安装输入源（TIS 类型/可选/ASCII、偏好记录、升级恢复结果）
bash rime/tools/verify_input_source.sh

# 清理 U.S.（默认只在 ABC 仍启用时删除 U.S.，保留 ABC 和其他源）
bash rime/tools/build_input_source_cleanup.sh
rime/.build/input-source-cleanup/InputSourceCleanup --dry-run
rime/.build/input-source-cleanup/InputSourceCleanup --apply
# 仅 `LocalBuild.plist` 中 SingleInputSource=true 的 v4 构建可只留鼠须管
# 需要回滚时恢复最近一次备份
rime/.build/input-source-cleanup/InputSourceCleanup --restore latest
```

详细说明见 [构建与发布](docs/build.md) 和 [测试](docs/testing.md)。

## 目录职责

| 路径 | 角色 |
|---|---|
| `default.custom.yaml`, `squirrel.custom.yaml` | 全局 Rime/Squirrel patch |
| `wubi86.custom.yaml`, `wubi86_pinyin.schema.yaml` | 五笔+拼音混输、云候选、直接 ASCII |
| `rime_frost.custom.yaml`, `luna_pinyin_simp.custom.yaml` | 白霜/明月方案的包内 patch |
| `lua/` | `wubi_pinyin_router.lua` 混输路由、`slash_literal.lua` 直接 ASCII |
| `distribution/data/` | 冻结的公共方案/词库资源快照；打包时覆盖上游 preset |
| `distribution/scripts/`, `Distribution` | PKG 安装策略和输入源恢复 |
| `native/squirrel/*.patch` | 对固定上游提交的前端补丁，按顺序应用 |
| `native/voice/` | RimeVoice helper + `libRimeVoiceBridge.dylib`；语音、词典、符号/GIF、OSS 同步 UI |
| `native/cloud_pinyin/` | 搜狗/Google/百度云候选插件 |
| `native/installer/` | `SourceRecovery` 升级恢复 + `InputSourceCleanup` 输入源清理工具 |
| `native/doubao-dictionary/doubao_push.cpp` | 独立的豆包词库推送 helper（不进 App/PKG） |
| `tools/` | 构建、签名、安装、测试和诊断脚本；见 [tools/README.md](tools/README.md) |
| `tests/` | Swift/Python 回归、隔离 librime harness、手动验证器 |
| `.build/` | 本地构建缓存和签名配置（Git 忽略，不要提交） |
| `dist/` | 已生成的 PKG、公证记录和 SHA（Git 忽略，不要提交） |

## 三层发布数据

1. 上游固定提交的 plum preset（提供本仓库没有的基础方案、OpenCC 和语言数据）。
2. `distribution/data/` 公共资源快照和 `distribution/VoiceDefaults.plist`。
3. 仓库根部的项目 YAML/Lua。

`tools/prepare_release_data.sh` 是唯一打包合同：它复制并覆盖上述三层，写入空个人词典模板，预编译 Rime 数据，移除 `installation.yaml`/`user.yaml`，并拒绝 symlink、userdb、混合词典和私有偏好进入包内。详细架构见 [architecture](docs/architecture.md)。

运行时优先级为：App 内 `SharedSupport` 默认值 → `~/Library/Rime` 用户覆盖 → OSS 管理的个人词条和学习快照。生产机器不要再用 `custom_phrase.txt` 软链；旧机器迁移方法见 [sync](docs/sync.md)。

## 开发方向

- 保持上游 Squirrel 可复现构建，不维护远端 fork；原生前端改动只通过 `native/squirrel/*.patch`。
- 五笔优先、短拼音混输、第五码顶字和云候选共存；默认右 Option 启动语音。
- Apple 本地识别和豆包二遍并存；凭证只在 Keychain；失败不静默切换云服务。
- 符号/GIF 面板不抢焦点；GIF 只复制，不自动粘贴。
- 多 Mac 个人词条、语音别名、热词和 Rime 学习快照通过 OSS 加密同步；同步/部署保留各会话的方案和中英文状态，输入未提交时延后维护；个人数据不进 PKG/Git。
- 任何涉及 IMK、麦克风、GIF 粘贴、安装器或 OSS 双机的改动，都必须保留人工桌面验收步骤。

## 文档索引

**先读（开发者/agent）**

- [AGENTS.md](AGENTS.md)：修改路径、禁区、测试和完成标准
- [architecture](docs/architecture.md)：源码权威位置、补丁顺序、数据流、安全边界
- [build](docs/build.md)：构建、签名、公证、打包、安装、回滚
- [testing](docs/testing.md)：主测试、专项测试、实时测试和人工验收矩阵

**功能**

- [voice-input](docs/voice-input.md)
- [doubao-speech](docs/doubao-speech.md)
- [doubao-dictionary](docs/doubao-dictionary.md)
- [cloud-pinyin](docs/cloud-pinyin.md)
- [slash-palette](docs/slash-palette.md)
- [sync](docs/sync.md)

**发布与参考**

- [signing](docs/signing.md)：证书、notary profile、签名故障
- [distribution/README.md](distribution/README.md)：包内公共资源来源和授权
- [tools/README.md](tools/README.md)：脚本地图

## 不变量

- `rime/custom_phrase.txt` 仍是 Git 跟踪的个人备份，但运行时由本机文件和 OSS 同步管理；不要把它当作新机器的部署方式。
- 不把 Keychain、`release.json`、用户词库、学习数据库、机器身份或签名私钥写入仓库、日志和安装包。
- 更新保留用户启用的键盘列表。升级前正在使用鼠须管时，恢复到鼠须管。注销或重启由用户决定。GIF 由用户粘贴。
- `SingleInputSource=true` 的 v4 构建中鼠须管自身是 ASCII-capable，可阻止系统按“当前源不能输入 ASCII”切走；但 Chromium/Electron（Chrome、1Password）会在密码框主动指定 ASCII 键盘布局，仍会切到 ABC，由前端 `SecureInputSourceRestore` 离开密码框后恢复。macOS 的锁屏/登录界面仍使用系统内置拉丁布局，且 System Settings 可能要求保留一个拉丁键盘布局。要强制删除 U.S. 用 `InputSourceCleanup --all-non-rime`，注销后复查是否回填；无法确认构建类型时先保留 U.S.。
- 安装器只替换 App，保留 `~/Library/Rime`、偏好和 Keychain；升级后若菜单栏异常但系统设置/实际输入正常，按 `TextInputMenuAgent` 显示缓存处理（重启代理或下次登录复查），不要反复重装或删输入源。
