# 测试

测试分四层：静态检查、离线回归、需要本机环境的专项/实时测试、桌面人工验收。模拟测试通过不能替代 IMK、麦克风、系统输入源、剪贴板或真实 OSS 双机验收。

## 1. 静态检查

```sh
git diff --check
bash -n rime/tools/*.sh
bash -n rime/distribution/scripts/preinstall rime/distribution/scripts/postinstall
python3 -m py_compile rime/tools/*.py rime/tests/*.py
```

符号生成器：

```sh
python3 rime/tools/generate_symbol_catalog.py --check
```

## 2. 主离线回归

```sh
bash rime/tools/test_voice_preferences.sh
```

这是日常改动的默认入口，覆盖：

- 语音快捷键、格式化、词典、手动编辑保护、剪贴板、设备/音频配置、蓝牙样本
- 直接 ASCII 空格、iTerm2 边界、方言/历史、`/fh`/`/gif` 状态机、符号目录、GIF 下载/剪贴板、非激活面板
- OSS 同步的签名、加密、合并/删除/冲突、userdb 路径、无 DELETE 锁和连接探测、无变化不部署、仅语音元数据不部署、忙时延后和等待学习快照
- 云候选 `core.h` 的排序、缓存、LRU、二进制边界（`test_cloud_core.sh`）
- Doubao 同步状态的只读解码（`test_doubao_sync_state.py`）
- 输入源恢复/清理（`test_source_recovery.sh`、`test_input_source_cleanup.sh`）

它不需要麦克风、真实云账号、Keychain、GUI 或用户词典；只写 `.build/` 和临时目录。

单项：

```sh
bash rime/tools/test_slash_palette.sh
bash rime/tools/test_rime_sync.sh
bash rime/tools/test_cloud_core.sh
```

`test_slash_palette.sh` 会先验证 `SlashSymbolData.swift` 与 `distribution/data/symbols.yaml` 一致。`test_rime_sync.sh` 默认只跑离线；设置 `RIME_SYNC_AK`/`RIME_SYNC_SK` 才跑真实 OSS 双临时客户端测试，测试使用唯一 `rime-sync-live-<uuid>/` 前缀，不写真实词库。

## 3. 专项离线测试

```sh
bash rime/tools/test_voice.sh          # 需要 say -v Tingting；会构建 voice helper
bash rime/tools/test_doubao_voice.sh   # 需要 Node.js；本机回环 mock，无真实账号
bash rime/tools/test_voice_rewrite.sh  # URLProtocol 注入，无真实模型
bash rime/tools/test_source_recovery.sh
bash rime/tools/test_input_source_cleanup.sh
bash rime/tools/test_input_source_migration.sh  # 需要 .build/squirrel/sources
bash rime/tools/test_voice_hud.sh      # 需要 macOS GUI 会话
```

`test_source_recovery.sh` 同时执行 `rime/tests/installer_policy_test.py`，检查安装器策略文本；`test_input_source_cleanup.sh` 验证清理目标、顺序和“至少保留一个 Squirrel 源”的安全门槛。`test_input_source_migration.sh` 依赖已 patch 的上游 checkout；没有 `.build/squirrel` 时不应把它当作已通过。`test_voice_hud.sh` 只操作测试自己的窗口，不读其他应用输入，但需要可用的 GUI 会话。

## 4. 发布/安装包

构建后：

```sh
python3 rime/tests/release_defaults_test.py \
  rime/.build/squirrel/build/Build/Products/Release/Squirrel.app
python3 rime/tests/notarization_workflow_test.py
```

`release_defaults_test.py` 在隔离目录部署包内默认数据，验证混输、方案、功能标记、无 symlink/用户数据/凭证，并确认预置默认值可被本地配置覆盖。`notarization_workflow_test.py` 使用假 notarytool 验证提交/恢复/装订流程。

需要 GUI/LaunchServices 的检查（只影响测试自己的暂存目录）：

```sh
python3 rime/tests/release_registration_test.py /path/to/Squirrel.app
```

## 5. 手动/实时验证

这些脚本不在主套件里，因为依赖已安装 App、真实网络或特定插件：

```sh
python3 rime/tests/verify_slash.py "/Library/Input Methods/Squirrel.app"
python3 rime/tests/verify_doubao_import.py "/Library/Input Methods/Squirrel.app"
python3 rime/tests/verify_local.py
python3 rime/tests/verify_mixed.py
python3 rime/tests/verify_cloud.py
python3 rime/tests/verify_cloud_live.py
RIME_SYNC_AK=... RIME_SYNC_SK=... bash rime/tools/test_rime_sync.sh
```

- `verify_slash.py` 用仓库 `distribution/data` 覆盖安装包中的旧数据，验证三方案直接 ASCII、`/fh`、`/bq`、`/mac`、`/gif`。
- `verify_doubao_import.py` 验证导入后的拼音词在混合五笔方案中的首选和提交。
- `verify_local.py` / `verify_mixed.py` 需要按 [cloud-pinyin](cloud-pinyin.md) 的说明先把源配置/词典部署到 `/tmp`。
- `verify_cloud.py` 需要 `RIME_CLOUD_TESTING=1` 构建的测试版云插件；`verify_cloud_live.py` 访问真实公开样例。
- 真实 OSS 测试只应在明确授权时使用凭证；凭证不要写进命令历史/仓库。

## 6. 手工验收矩阵

每次涉及对应路径的发布至少覆盖：

| 范围 | 验收 |
|---|---|
| Rime 配置 | 五笔/拼音混输、第五码顶字、`zz` 反查、直接 ASCII 半/全角、`/fh`、`/bq`、`/mac`；短码不显示云历史（`wftc`→`什么`、`im`→`没`），长拼音云历史仍可用；`jixu` 选中第二候选 `继续` 按 `Control+Shift+Up` 后它升到第一且高亮留在它上面；`wubi86_boost` 中留下条目 |
| 云历史 UI | 用户词典 →“云历史…”：Command/Shift 多选和全选后批量改学习次数、删除/恢复；删除后状态为“已屏蔽”，候选窗立即不再出现该词，OSS 同步后仍保持；另一台同步后一致；`custom_phrase` 不受加权快捷键影响 |
| 语音 | TextEdit、iTerm2、浏览器/Codex；持续上屏、停顿、切应用、手动编辑保护、复制结果 |
| 符号/GIF | 面板不抢焦点、查询/分类/键盘/点击、GIF 只复制且能在微信/QQ/浏览器 ⌘V |
| 安装器 | 双击 PKG、管理员认证、输入源是否出现、菜单可切换、升级保留词库/偏好/Keychain；升级前分别在鼠须管/ABC/豆包，升级后停在原源且不要求注销。单源版本在系统设置中只应出现一个“鼠须管”（简体中文分组，不能显示为英文 Squirrel），旧 `.Hans`/`.Hant` 记录被合并。安装后必须能直接切到鼠须管；若可选但切不过去，说明 IMK server 未绑定新源，需重启 Squirrel。菜单栏图标/列表应与系统设置一致；若菜单栏空白或缺项但系统设置列表和实际输入正常，记录为 `TextInputMenuAgent` 显示缓存，下次登录/重启复查 |
| 只启用鼠须管时升级 | 用 PKG 和本机脚本各验证一次。安装前、恢复完成后和下次登录后分别比较 `com.apple.HIToolbox` 的 `AppleEnabledInputSources` 与 `com.apple.inputsources` 的 `AppleEnabledThirdPartyInputSources`。键盘输入源应始终只有鼠须管。安装期间原进程应能继续输入，下次启动后核对新版本并实际输入中英文。另用已启用 ABC 的配置验证会话刷新仍可用，已启用的源不变 |
| 安全输入 | 先运行只读的 `bash rime/tools/verify_input_source.sh` 确认 TIS 中 `im.rime.inputmethod.Squirrel` 为 `TISTypeKeyboardInputMethodWithoutModes` 且 `IsASCIICapable=true`，并出现在 `TISCreateASCIICapableInputSourceList`；否则系统设置不允许删除最后一个拉丁键盘。对不主动指定键盘布局的密码框，输入源应保持鼠须管并可直接输入 ASCII。对 1Password/Chrome 等 Chromium/Electron 密码框，App 会主动把文档钉到 ABC 键盘布局，此时切到 ABC 是预期行为；在密码框内必须能输入 ASCII，且鼠须管的语音快捷键、`/fh`/`/gif` 和直接文本注入不得向密码框写入非 ASCII。另开 Terminal 并打开“安全键盘输入”后切到 TextEdit，鼠须管中文输入不应被强制成英文（后台泄漏的安全输入不应影响其他 App） |
| 安全输入恢复 | 在 1Password/Chrome 密码框触发 ABC 后：停留在密码框内应保持 ABC；切到其他 App、离开密码框或退出 1Password 后 1–3 秒内应自动回到鼠须管（日志 `subsystem == "im.rime.inputmethod.Squirrel"` 可见 `secure input forced an ASCII source` 与 `restored Squirrel after secure input`）。连续快速回切最多 3 次后应停止尝试，不再和 App 拉锯；锁屏期间不执行恢复。`verify_input_source.sh` 应报告 `SecureInputSourceRestore=true` |
| 锁屏恢复 | 在鼠须管下锁屏（⌃⌘Q）再解锁，1–3 秒内应回到鼠须管；锁屏前手动切到 U.S. 再锁屏，解锁后应保持 U.S. |
| 输入源清理 | `InputSourceCleanup --dry-run/--apply` 在 ABC 启用时删除 U.S.，保留 ABC 和其他源；备份可恢复；重启后复查 ABC/豆包未回填（若回填，记录系统版本和复现步骤）。单源 v4 构建中鼠须管是 ASCII-capable，但 macOS 锁屏/登录界面仍使用系统内置拉丁布局，System Settings 也可能不允许删除最后一个拉丁键盘布局；强制执行 `--all-non-rime` 后必须注销复查是否回填。旧版多模式构建仍需保留 U.S. 等拉丁底座。macOS 26 的 `TISDisableInputSource` 可能假成功，必须检查偏好数组/系统设置列表 |
| 同步状态保护 | 分别让两个应用保持中文/英文，手动同步、等待自动同步、更新远端固定短语触发部署后，确认各自状态与方案不变；未提交编码期间同步应延后，提交后恢复同步；连续同步/部署后仍保留原状态 |
| OSS 同步 | 两台机器各加一条词/别名/热词，保存并同步；另一台下拉；学习词双向出现 |
| Doubao 导入/推送 | 预览不写文件、合并后热词默认关闭；推送 helper 版本/hash、iPhone 可见、恢复本地备份不删云端 |

人工验收结果写进最终报告，注明测试机型、系统版本、安装包版本和未覆盖项。
