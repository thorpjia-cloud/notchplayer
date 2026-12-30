# notchplayer 工作约定

## 主对话与「NotchNook工地」的分工

- **主对话负责排查、分析和定方案。** 主对话亲自核对现场、日志和代码，复现问题，判断根因和取舍，向用户说明方案及关键分支的处理办法。派工时明确改动范围、必须保留的行为和验收标准。不得把查因或选方案交给工地。
- **「NotchNook工地」只做代码执行。** 按主对话确定的方案修改代码，执行约定的最小验证，并按已有授权完成构建、安装和版本管理。向主对话回报实际改动、验证结果和提交记录。
- **遇到新问题交回主对话。** 如果证据与方案冲突、出现新的故障或需要改变方案，工地暂停受影响的改动，回报触发条件、实际结果和相关证据，等主对话决定下一步。不得自行扩展排查、换方案或扩大改动范围。
- **主对话负责跟进和验收。** 主对话核对实际改动和运行结果，向用户汇报进度、结论和未解决的问题。视觉效果由用户确认。

## Git 版本控制与预览

用户已授权：今后每次修改 notchplayer 并完成相应验证后，直接同步到 `https://github.com/thorpjia-cloud/notchplayer.git`，保留版本记录供回退，无需逐次确认推送。2026-10-13 用户进一步要求将此仓库公开，提供朋友可直接安装的免费发行包，并标注 NotchNook、Apple 灵动岛和 REA 的致谢；公开操作完成后的日常提交继续沿用这个仓库。

- 沿用此仓库的 `origin` 和 `main`；按用户本轮请求完成公开后保持公开，不另建仓库。发布前不混入个人路径、调试日志或凭据。
- 只提交本次项目相关改动，不混入凭据、个人文件、调试日志或未完成的其他工作。
- 每轮可运行的应用改动（包括本地预览和后续微调）通过最小技术验证后，立即建立独立 Git commit，并按已有授权同步 GitHub。在进入下一轮修改前留下可追溯、可回退的记录，无需等待视觉验收或正式发包。
- 技术验证采用能覆盖本次影响的最小检查。应用改动应编译、检查签名并运行受影响流程；视觉效果按本轮约定由用户验收。交付时报告短提交哈希、是否已同步、是否已验收及正式发布状态；待视觉验收的预览明确标注。纯文档和路径说明不要求重新编译应用。
- Git 版本控制与正式发包分别执行。用户要求“先不发包”时，仍应提交并同步技术验证通过的改动；用户明确要求不推送时，先保留独立本地提交。网络或权限导致同步失败时，也保留本地提交并说明尚未上传。
- 针对某项回退，另建独立恢复提交，仅撤销指定范围，保留其他改动与原提交历史。验证失败先修复；尚未完成约定验收或未获发布授权的预览不得标为正式发布。

## 版本与可恢复文件

- 按已有发布授权和本轮用户验收约定正式发版。仅正式发版时递增应用版本号与 `CFBundleVersion`，保持 `build.sh`、README 和应用版本一致；当前正式基线为 `0.2.109`。预览、微调、单项回退及纯文档修改均保留 Git 提交记录，实际发布时另建发布提交。
- 自 0.2.104 起仅发布 Apple Silicon（arm64），构建主应用和媒体适配器为 arm64，并制作 `Releases/notchplayer-<版本>-macOS-arm64.zip` 和对应 DMG，保留已签名的应用与历史通用包。
- 在 `Releases/SHA256SUMS` 中追加对应校验值，并更新恢复说明；保留既有版本的压缩包及校验值，不覆盖或删除历史包。
- 正式发布提交包含相应版本说明、构建文件、恢复包和更新清单，创建不可变的 annotated tag `v<版本>`，让标签指向对应的发布提交。
- 推送前获取远端状态，保留远端已有工作；推送完成后核对远端分支与本地提交一致，应用发布还需核对版本标签指向。
- 不强制推送、不移动已发布标签、不重写已同步历史。需要回退时，从指定标签取源码或应用包；如需回退主分支，使用新的恢复提交保留历史。

## 现有工程约束

- 应用安装路径为 `/Applications/notchplayer.app`，启动入口为 `打开notchplayer.command`，兼容旧的 `~/Applications/notchplayer.app` 安装；构建使用项目相对路径。
- `local.nooklab.prototype` 是沿用的应用权限身份，不因名称或目录调整而更改。
- 本地 `Backups/` 和 `dist/` 不纳入 Git；远端恢复材料使用 `Releases/`。
- 修改歌词匹配、请求或时间轴后，运行 `zsh Tools/check-lyrics.sh`。涉及监听、播放时钟、缓存或显示边界时，再运行 `zsh Tools/check-lyrics-diagnosis.sh`。两项检查均可离线运行。

- 0.2.67 起使用 Sparkle 更新。应用版本及 `CFBundleVersion` 均需递增；使用 `Tools/package-release.sh` 生成签名更新列表。Apple Silicon 更新条目必须明确包含 `sparkle:hardwareRequirements=arm64`，保留已发布的兼容版本条目供旧 Intel 用户使用。GitHub Release 必须同时上传 `appcast.xml` 和对应 ZIP，附件就绪后再发布为 Latest；签名私钥留在钥匙串，禁止提交。

## Agent skills

### Issue tracker

Engineering skill tasks and specs use local Markdown under `.scratch/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the five default Matt Pocock triage roles. See `docs/agents/triage-labels.md`.

### Domain docs

Use the single-context layout. See `docs/agents/domain.md`.
