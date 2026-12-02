# Repository instructions

## Git workflow

- Use a separate Git worktree and a dedicated branch for every development task.
- Put worktrees under `/private/tmp`, which Spotlight does not index (see below).
- After completing each development task, merge its branch into `main`.

## Mac 上只保留一份 Maokai

用户的 Maokai 只有 `/Applications/maokai.app` 这一份，靠应用内更新升级，PKG 固定安装到这里。

- 开发和验证时不要把 Maokai 安装、复制或升级到 `/Applications`、`~/Applications` 或主目录下的其他位置。`/Applications/maokai.app` 由 PKG 安装后属于 root，移动或替换失败时停下来告诉用户，不要换个位置安装。
- macOS 启动检查用 `python3 tool/release.py check-macos --dmg <DMG> [--expect <版本+构建号>]`。它在名称以 `.noindex` 结尾的临时目录里启动应用，结束后从 LaunchServices 注销并删除这份副本。它提示 Maokai 正在运行时，请用户先退出，不要结束用户的应用。
- 不要在主目录下（包括本仓库的 `build/`）构建或运行 macOS 版：Spotlight 会把那里的每个 `maokai.app` 都列成一个应用。
- 不要为了验证去运行 `~/Applications/Maokai.app` 或 `/Applications` 下的副本；用户的安装只有一份，验证时不要再启动、升级或恢复它。

## 发布 Maokai 正式版

用户说「发布」时按本节执行，使用 `tool/release.py` 和 `tool/github_release.py`，不要手工改版本号或手工拼 `gh release` 命令。工具的说明见 README「构建和发布」。

### 本机环境

```sh
export PATH="$HOME/.local/share/flutter/bin:$PATH"   # Flutter 3.50.0
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
export ANDROID_HOME=/opt/homebrew/share/android-commandlinetools
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export MAOKAI_NATIVE_CACHE="$HOME/.cache/maokai/native-cache"
```

- APK 用本机 `~/.android/debug.keystore` 签名，证书指纹固定在 `android/release-certificate.sha256`。这个 keystore 丢了，已安装的 Android 用户就无法再更新：不要删除或重新生成它，换机器时一起迁移。
- `gh` 已登录 `renjiegod`。maokai-server 管理口令在钥匙串 `maokai-server-admin`。
- Windows 包没有本地工具链，由 GitHub Actions 的 `windows-package.yml` 构建。

### 步骤

1. **版本和说明**：在任务分支的 worktree 里运行 `python3 tool/release.py bump X.Y.Z`（新功能升次版本号，修复升修订号；它会同时改 4 处版本号并把构建号加一），提交为 `Release Maokai X.Y.Z with …`，合并到 `main` 并推送。发布说明写到仓库外，例如 `/private/tmp/maokai-vX.Y.Z/notes.md`，格式沿用 v0.2.0：几条功能要点，然后是各平台该下载哪个安装包，最后写清从哪些旧版本可以应用内更新。
2. **构建**：在发布提交的干净 worktree 上构建，三条命令可以并行：
   ```sh
   W=/private/tmp/maokai-vX.Y.Z
   git fetch origin && git worktree add --detach "$W/source" <发布提交>
   cd "$W/source" && flutter pub get --offline --enforce-lockfile
   python3 tool/release.py build android --output "$W/packages"
   python3 tool/release.py build macos   --output "$W/packages"
   python3 tool/github_release.py windows --ref <发布提交> --output "$W/packages"
   ```
   macOS 包构建好后做启动检查：`python3 tool/release.py check-macos --dmg "$W/packages/macos/Maokai-macOS-arm64.dmg"`。发布后检查公开下载的 DMG 也用这条命令。
3. **草稿**：`python3 tool/github_release.py draft --packages "$W/packages" --notes "$W/notes.md"`。它检查三端版本、构建号和提交一致、构建时工作区干净、提交已在 `main`、版本高于当前正式版，上传后核对 GitHub 记录的 SHA-256。
4. **正式发布**：`python3 tool/github_release.py publish vX.Y.Z --wait 40`。等该提交的 CI 全部通过后转为正式版，并把版本信息推送到 maokai-server，最后核对服务器的 `latest.json`。
5. **收尾**：`git worktree remove "$W/source"`，向用户汇报 Release 链接、各平台安装包和 maokai-server 上的版本。

### 出错时

- `draft` 说回执不一致或工作区不干净：删掉 `packages/<平台>`，在发布提交的干净 worktree 上重新构建该平台。
- `build android` 说签名证书不符：停止发布并告诉用户。只有用户明确接受「所有已安装的 Android 用户都要卸载重装」时，才设置 `MAOKAI_ANDROID_NEW_CERTIFICATE=1`。
- 发布提交的 CI 失败：先修复并提交到 `main`。版本号未发布过就保持不变，删掉草稿（`gh release delete vX.Y.Z --yes`），在新提交上重新构建三端。
- maokai-server 推送失败：重试 `python3 tool/github_release.py server-push vX.Y.Z`。服务端本身的部署在 `~/code/renjiegod/maokai-server`，见那个仓库的 README 和 `deploy/deploy.sh`。
- 已发布的版本有严重问题：不要删除 Release，发修复版本。需要先停止推送时，`gh release edit vPREV --latest` 并 `server-push vPREV --allow-older`；已经升级的设备不会降级。
- 这些情况不要自行绕过，先告诉用户：要从未合并到 `main` 的提交发布，或要跳过 CI。
