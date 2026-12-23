# notchplayer 工作约定

## 修改完成后同步仓库

用户已授权：今后每次修改 notchplayer 并完成相应验证后，直接同步到 `https://github.com/thorpjia-cloud/notchplayer.git`，保留版本记录供回退，无需逐次确认推送。2026-10-13 用户进一步要求将此仓库公开，提供朋友可直接安装的免费发行包，并标注 NotchNook、Apple 灵动岛和 REA 的致谢；公开操作完成后的日常提交继续沿用这个仓库。

- 沿用此仓库的 `origin` 和 `main`；按用户本轮请求完成公开后保持公开，不另建仓库。发布前不混入个人路径、调试日志或凭据。
- 只提交本次项目相关改动，不混入凭据、个人文件、调试日志或未完成的其他工作。
- 验证采用能覆盖本次影响的最小检查。应用改动应编译、检查签名并运行受影响流程；视觉修改应查看运行界面。纯文档和路径说明不要求重新编译应用。
- 验证失败先修复；尚未验证通过的应用改动不得标为完成版本。网络或权限导致同步失败时，保留本地提交，并明确说明尚未上传。

## 版本与可恢复文件

- 每轮通过验证的应用改动递增版本号，保持 `build.sh`、README 和应用版本一致；当前基线为 `0.2.106`。纯文档或项目管理规则修改保留提交记录即可，不必增加应用版本。
- 自 0.2.104 起仅发布 Apple Silicon（arm64），构建主应用和媒体适配器为 arm64，并制作 `Releases/notchplayer-<版本>-macOS-arm64.zip` 和对应 DMG，保留已签名的应用与历史通用包。
- 在 `Releases/SHA256SUMS` 中追加对应校验值，并更新恢复说明；保留既有版本的压缩包及校验值，不覆盖或删除历史包。
- 提交源码、依赖变更、版本说明及恢复包，创建不可变的 annotated tag `v<版本>`，让标签指向对应的版本提交。
- 推送前获取远端状态，保留远端已有工作；推送完成后核对远端分支与本地提交一致，应用发布还需核对版本标签指向。
- 不强制推送、不移动已发布标签、不重写已同步历史。需要回退时，从指定标签取源码或应用包；如需回退主分支，使用新的恢复提交保留历史。

## 现有工程约束

- 应用安装路径为 `/Applications/notchplayer.app`，启动入口为 `打开notchplayer.command`，兼容旧的 `~/Applications/notchplayer.app` 安装；构建使用项目相对路径。
- `local.nooklab.prototype` 是沿用的应用权限身份，不因名称或目录调整而更改。
- 本地 `Backups/` 和 `dist/` 不纳入 Git；远端恢复材料使用 `Releases/`。

- 0.2.67 起使用 Sparkle 更新。应用版本及 `CFBundleVersion` 均需递增；使用 `Tools/package-release.sh` 生成签名更新列表。Apple Silicon 更新条目必须明确包含 `sparkle:hardwareRequirements=arm64`，保留已发布的兼容版本条目供旧 Intel 用户使用。GitHub Release 必须同时上传 `appcast.xml` 和对应 ZIP，附件就绪后再发布为 Latest；签名私钥留在钥匙串，禁止提交。

## Agent skills

### Issue tracker

Engineering skill tasks and specs use local Markdown under `.scratch/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the five default Matt Pocock triage roles. See `docs/agents/triage-labels.md`.

### Domain docs

Use the single-context layout. See `docs/agents/domain.md`.
