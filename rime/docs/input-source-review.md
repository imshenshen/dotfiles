# 输入源 ASCII-capable 与平滑升级审查

## 0. 审查结论（2026-11-12，取代下文第 4 节的推荐）

> **2026-11-12 15:15 更新：本节“保留 v4”的结论已被实测推翻。** jdmbp14 从 `044702`（已注销过、菜单和系统设置都正常）原地升级到 TIS 键完全相同的 `064625`，不注销：菜单栏里鼠须管消失、无法输入，当前源落到 ABC；`verify_input_source` 全 PASS，SourceRecovery 也报告已选中鼠须管。Mac mini 同包升级后能输入，但菜单下拉为空、系统设置只列 U.S.，重启 `TextInputMenuAgent`/`TextInputSwitcher` 无效。所以 WithoutModes 单源在 macOS 26 上**每次替换包都可能失效**，不是一次性迁移成本。另：本机会话内 `TISRegisterInputSource` 对 `~/Library/Input Methods` 的新测试 bundle 返回 0 但 TIS 列表不出现，会话内无法做模式 ASCII 实验。下一步见 README 当前状态。

> **15:45 再更新：** `073214`（不重复注册、不 `open -g`、选中前结束旧进程）在 jdmbp14 上注销后原地升级：**不注销即可输入中文**，但输入法菜单仍消失。Mac mini 上重启 `TextInputMenuAgent`、`TextInputSwitcher`、`ControlCenter` 均无效；用辅助功能读取菜单只有“显示表情与符号/显示虚拟键盘/打开键盘设置…”，选中 U.S. 时也不列任何输入源。同一会话里 `TISEnableInputSource`（豆包父源）返回 0 但不生效。v3 时 jdmbp16 升级后也出现过菜单空白，所以菜单丢失与单源/模式结构无关，是会话内覆盖安装后系统菜单不刷新；目前只有退出登录能恢复。

~~保留 v4 单父源（`TISTypeKeyboardInputMethodWithoutModes` + 父源 repertoire 含 `Latn`），不做方案 A。~~

- v4 已在 Mac mini 实测 `IsASCIICapable=true` 且出现在 `TISCreateASCIICapableInputSourceList`；目标“密码框不切走、可只留鼠须管”在机制上已满足。
- 方案 A 的前提没有证据，且有反证：本机只读查询 TIS——
  - 豆包父源 `tsInputMethodCharacterRepertoireKey=[Latn,Hans,Hant]` → 父源 `ascii=1`，但唯一可选的 `.pinyin` 模式 `ascii=0`（父源 repertoire 不传给模式）；
  - Kotoeri 只有 `tsInputModeScriptKey=smRoman` + `TISIntendedLanguage=en` 的 Roman 模式 `ascii=1`，`smJapanese` 模式均 `ascii=0`；
  - 系统简体/繁体中文（SCIM/TCIM）所有模式 `ascii=0`。
  模式的 ASCII 能力看起来由模式自身脚本/语言决定；要让中文模式 `ascii=1` 很可能必须伪装成 `smRoman`/`en`，又回到“语言分组显示英文”的问题。
- 方案 A 也不能免注销：Mac mini、jdmbp14 已是 v4，退回模式拓扑是又一次拓扑变化。拓扑变化（模式 ↔ 无模式）在长会话里需要一次注销，这是**每台机器一次性**的迁移成本，不是“每次升级都要注销”。只剩 jdmbp16（v3）需要这一次。
- 方案 B（`kickstart imklaunchagent`）不采用：旧类型缓存在各客户端进程的 HIToolbox 和菜单代理里，只重启一个私有 agent 不能保证刷新，还会打断其他输入法。
- 真正需要验收的是 **v4 → v4 原地升级**（拓扑不变）：不注销、菜单可选、升级前在鼠须管则升级后仍在鼠须管。
- 以后不要再改 Info.plist 中影响 TIS 的键（类型、repertoire、语言、图标、显示名）；任何此类改动都可能需要再注销一次。`CFBundleDevelopmentRegion`/`TISIconIsTemplate` 只是显示，若要改应等到确有必要并与其他 TIS 元数据改动合并为一次发布。

读 TIS 时的陷阱：输入模式的 `IsEnabled=true` 只表示“在父源内默认启用”，父源未启用时它不代表用户启用了该源（本机豆包 `.pinyin`、Kotoeri 日语模式都是这样）。判断用户列表要看父源或偏好数组。

本轮修复：

1. **安全输入作用域**：原实现用全局 `IsSecureEventInputEnabled()`；任何后台进程泄漏 Secure Event Input（或别的窗口开了终端“安全键盘输入”）都会让所有 App 被强制英文。现在读取 `kCGSSessionSecureInputPID`：所有者是“非活跃、且不是当前客户端的普通 App”时视为泄漏，不强制；所有者未知、是辅助进程、是活跃 App 或就是客户端 App（1Password Quick Access）时仍强制 ASCII。策略在 `SecureInputPolicy`，由 `test_input_source_migration.sh` 覆盖。
2. **`InputSourceCleanup` 写错选中记录**：v4 单源下它把 `{Input Mode: im.rime.inputmethod.Squirrel, InputSourceKind: Input Mode}` 写进 `AppleSelectedInputSources`/`AppleSavedCurrentInputSource`，这是一个不存在的模式（推断：下次登录 TIS 找不到它，只能回落到 U.S./ABC；未在真机复现）。现在单源写成 HIToolbox 自己使用的 `{Bundle ID, InputSourceKind: Keyboard Input Method}`；`--all-non-rime` 也能识别其他无模式输入法。

下一步验收（需要人工、解锁桌面和管理员认证）：

1. jdmbp14（`20261112.044702`）是纯 v4 → v4：新包 Info.plist 除版本号外与 044702 完全相同。先切到鼠须管，再装新包；不注销，确认菜单可选、仍停在鼠须管，并运行 `bash rime/tools/verify_input_source.sh`。
2. Mac mini（`041237`）升级会多一个 `TISIntendedLanguage=zh-Hans` 元数据变化；语言分组可能要到下次登录才更新，不影响判断“可选/可输入”。
3. 中文模式下进 1Password/密码框：保持鼠须管、直接输入 ASCII；Terminal 开“安全键盘输入”后切到 TextEdit，中文输入不受影响。
4. jdmbp16（v3）升级时接受一次注销，之后按第 1 条验收。

### 0.1 2026-11-15 追加：1Password/Chromium 密码框强制 ABC 已实锤

- 现象：Mac mini 在 1Password 使用期间反复出现“自己切到 ABC”。只读排查排除了鼠须管、输入法菜单、Caps Lock、fn、系统输入源快捷键和通知；`TextInputMenuAgent` 只在用户手动点菜单切回鼠须管时记录 `perform action for menu item`，切到 ABC 时没有任何菜单动作。
- 实锤：实时监控 `cfprefsd` 后捕获到 —— `01:14:10.962 1Password (pid 50718) wrote the key(s) ... com.apple.HIToolbox`，`01:14:10.972 Squirrel: selected com.apple.keylayout.ABC front=com.1password.1password secure=true owner=com.1password.1password`。是 1Password 自己写入输入源偏好，10 ms 后系统生效。
- 机制：1Password 是 Electron/Chromium，密码框里调用 `TISCopyCurrentASCIICapableKeyboardLayoutInputSource` + `TSMSetDocumentProperty`/`TSMRemoveDocumentProperty`，把文档钉到 ASCII **键盘布局**。该 API 按定义只返回 `TISTypeKeyboardLayout`，鼠须管是输入法（`TISTypeKeyboardInputMethodWithoutModes`），所以 `tsInputMethodCharacterRepertoireKey` 里的 `Latn` 和 `IsASCIICapable=true` 对这条路径无效；它们只用于阻止系统“当前源不能输入 ASCII”时的自动切换。
- 修复：前端 `InputSourceRestorer` 在切换发生时若安全输入开启且所有者就是刚获得焦点的 App，记录这次切换；之后在安全输入结束、所有者退出、或所有者不再是前台 App 时重新选中鼠须管。所有者仍在前台密码框内时保持 ABC（不抢），连续快速回切 3 次后放弃。安全输入是会话级标志，后台泄漏不会阻止恢复；`SecureInputPolicy` 仍保证其他 App 不被强制英文。功能标记 `SecureInputSourceRestore=true`。
- 2026-11-15 15:04 / 15:13 真机验证：1Password 强制 ABC 后 1 秒、Chrome 密码框停留 16 秒离开后，均自动恢复鼠须管，前后无输入法菜单操作。2026-11-15 21:11:56 另见 Codex：`selected ABC front=com.openai.codex secure=false owner=-`，ChatGPT/Codex（bundle `com.openai.codex`）的 `Codex Framework` 同样导入 `TISCopyCurrentASCIICapableKeyboardLayoutInputSource`/`TSMSetDocumentProperty`/`TSMRemoveDocumentProperty`，但它不在安全输入上下文，当前构建不会自动恢复。2026-11-15 决定先只覆盖安全输入场景，Codex 继续观察；若高频再讨论扩展到“非安全输入、App 主动切 ABC”的通用恢复。

## 1. 初始目标

- 不因为 Secure Event Input（1Password、密码框等）导致输入法被切走。
- 锁屏/登录界面如果必须使用系统拉丁布局，可以接受；解锁后必须回到鼠须管。
- 升级新版本时平滑替换，不需要注销/重新登录 Mac。
- 最终目标仍是只保留鼠须管；旧版多模式构建才强制要求保留 U.S./ABC。

## 2. 当前版本与现象

| 机器 | 版本 | 输入源结构 | 现状 |
|---|---|---|---|
| Mac mini | `20261112.041237` | 单父源 `WithoutModes` | `ascii=true`；1Password 可用；语言分组仍是 `en`，显示名 `Squirrel`；U.S. 保留。锁屏临时切 U.S.，解锁后曾观察到回到鼠须管。写文档时当前选中为 U.S.，需确认是否手动切换 |
| jdmbp14 | `20261112.044702` | 单父源 `WithoutModes` | `TISIntendedLanguage=zh-Hans`，`ascii=true`；安装后菜单灰色、无法选中，注销重登后恢复；U.S./ABC 保留 |
| jdmbp16 | `20261109.110533`（v3） | 父源 + Hans/Hant 模式 | 尚未升级 v4 |

v4 关键标记：

```text
ParentSourceRecoveryVersion=4
SingleInputSource=true
ASCIIInputSource=true
```

## 3. 根因分析

### 3.1 安装后灰色、必须注销

v4 移除了 `ComponentInputModeDict`，输入源类型从：

```text
TISTypeKeyboardInputMethodModeEnabled / TISTypeKeyboardInputMode
```

变成：

```text
TISTypeKeyboardInputMethodWithoutModes
```

TIS 偏好和属性会立即更新，远程查询能看到：

```text
enabled=true selectable=true ascii=true
```

但 `imklaunchagent`/`TextInputMenuAgent` 按登录会话缓存输入法类型和 IMK 连接。旧会话仍记着 Hans/Hant 模式结构，导致：

- 菜单项灰色或不可选
- `TISSelectInputSource` 返回成功，但随后退回 ABC
- Squirrel 进程仍在运行（Option 语音可用），只是 IMK 输入源没有正确绑定

注销会重建整个 IMK/TIS 会话，所以能恢复。长会话的 jdmbp14 复现；较新的 Mac mini 会话未复现。重启 `TextInputMenuAgent` 不足以修复。

### 3.2 上游是否有 bug

不是上游 Squirrel 的 bug。上游始终保留 `ComponentInputModeDict`，升级前后输入源拓扑不变，不会触发 macOS 的缓存。问题来自我们“原地改变输入源类型”的单源改造。

### 3.3 ASCII-capable 的关键条件

- 父源或模式的 `IsASCIICapable` 由字符集决定，`tsInputMethodCharacterRepertoireKey` / `tsInputModeCharacterRepertoireKey` 必须包含 `Latn`。
- 只有 Hans/Hant 时，即使移除了 `ComponentInputModeDict`，TIS 仍报告 `IsASCIICapable=false`。结果是：
  - 1Password 仍切到 U.S.
  - System Settings 不允许删除最后一个拉丁键盘
- 系统已有反例证明输入模式可以 ASCII-capable：
  - `VietnameseTelex`：`TISTypeKeyboardInputMode`，`ascii=true`
  - `Kotoeri Romaji`：`TISTypeKeyboardInputMode`，`ascii=true`
  - `Japanese Kana`：`TISTypeKeyboardInputMode`，`ascii=false`

### 3.4 锁屏与 U.S. 删除

- 锁屏/登录界面由 `loginwindow` 管理，不加载第三方输入法，使用系统内置拉丁布局。锁屏临时切 U.S. 无法通过鼠须管消除；解锁后应恢复用户的鼠须管会话。
- System Settings 的减号灰色，是因为 macOS 通常要求保留至少一个拉丁键盘布局。Squirrel 是输入法，不一定会被当成键盘布局。
- `InputSourceCleanup --all-non-rime` 可以通过偏好写入强制删除 U.S.，但注销后系统可能回填；删除前应确认 1Password/普通密码框正常。

### 3.5 其他元数据问题

- `TISIntendedLanguage=zh-Hans` 已修复语言分组（jdmbp14 的 TIS `languages=zh-Hans`）。
- TIS 显示名仍是 `Squirrel`，可能受 `CFBundleDevelopmentRegion=English` 影响；可考虑改为 `zh-Hans`。
- 图标 URL 已是 `Contents/Resources/rime.pdf`；如果菜单仍显示错误图标，可评估 `TISIconIsTemplate=true`。
- v4 的 `SourceRecovery` 已加入“注册后重启 Squirrel”，避免安装器启动的进程一直处于半绑定状态。

## 4. 修改方向

### 方案 A（推荐）：回到上游拓扑，只保留一个 `.Hans` 模式

保留 `ComponentInputModeDict`，只暴露一个可选模式：

```text
父源：TISTypeKeyboardInputMethodModeEnabled，不可选
└─ Squirrel.Hans：TISTypeKeyboardInputMode，可选
   TISIntendedLanguage=zh-Hans
   tsInputModeCharacterRepertoireKey = Latn, Hans, Hant
   tsInputModeMenuIconFileKey = rime.pdf
```

预期：

- `Squirrel.Hans` 的 `IsASCIICapable=true`（需实机验证）
- 输入源类型和 ID 跨版本不变，不再触发 IMK 缓存，不需要注销
- 不需要 `SourceRecovery` 把 Hans/Hant 迁移成父源
- 名称、图标、语言分组沿用模式元数据
- 仍然只有一个可见、可选的鼠须管输入源

代价：

- 已安装 v4 单父源的机器（Mac mini、jdmbp14）切回 `.Hans` 模式本身又是一次拓扑变化，可能需要最后一次注销；之后升级稳定。
- 需要改回/简化 `InputSource.swift`、`Main.swift` 和 `SourceRecovery` 的单源逻辑。

### 方案 B（备选）：保留单父源，安装后重置 IMK 缓存

保留 v4，在 `SourceRecovery` 注册后尝试：

```sh
launchctl kickstart -k gui/$UID/com.apple.imklaunchagent
```

可能免注销刷新 IMK 缓存，但依赖系统私有 agent，尚未验证，且可能中断其他输入法。

### 方案 C（不推荐）：接受一次性注销

保留 v4，安装说明要求注销一次。与初始“平滑升级”目标冲突，仅作为兜底。

## 5. 建议的验证顺序

1. 构建方案 A 的测试包，确认 `Squirrel.Hans` 的 TIS 属性：
   - `TISTypeKeyboardInputMode`
   - `IsASCIICapable=true`
   - `TISIntendedLanguage=zh-Hans`
   - 只出现一个可见鼠须管模式
2. 中文模式下测试 1Password/密码框：保持鼠须管，可直接输入 ASCII。
3. 锁屏再解锁：确认解锁后 `AppleSelectedInputSources` 回到鼠须管。
4. 从 v3/v4 原地升级到方案 A：确认不需要注销、菜单不灰、旧词库/设置不变。
5. 最后再决定是否删除 U.S.，并注销验证是否回填。

## 6. 请审查的问题

- 对“IMK 会话缓存导致灰色/必须注销”的判断是否成立？
- 方案 A 中给 `.Hans` 模式的 `tsInputModeCharacterRepertoireKey` 加 `Latn`，是否足以让模式 `IsASCIICapable=true`？
- 只保留一个 `.Hans` 模式是否满足“只保留鼠须管”的目标，还是应保留父源单源方案？
- 从 v4 单父源切回 `.Hans` 模式的一次性迁移，是否有更低成本的路径？
- `CFBundleDevelopmentRegion=zh-Hans` / `TISIconIsTemplate=true` 是否应一并加入？
