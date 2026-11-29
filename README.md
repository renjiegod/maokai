# Maokai

面向自建 Emby 的电影和剧集客户端，支持 Android 手机、Android TV、搭载 Apple Silicon 的 Mac（macOS 13 或更新版本）和 Windows。Android 手机和 TV 使用 Media3，桌面使用 libmpv。项目采用原创界面。

## 连接电脑上运行的 Clash

1. 在电脑 Clash 打开「允许局域网连接」。电脑和电视要能在局域网互访。
2. 在 Maokai 的添加服务器页输入 Emby 地址，打开 HTTP 代理，填电脑的局域网 IP 和 Clash 设置页显示的 HTTP 或 Mixed 端口。Clash 启用了认证时，填写它的代理账号和密码。
3. 测试连接后登录。所选线路同时用于 API、海报、原文件、HLS、外挂字幕和会话上报。

在「设置 → 连接线路」或播放页的「线路」中可以查看每条已保存线路的 Emby 接口响应时间，点「检测延时」可刷新。播放中切换线路时，当前剧集会从原进度重新打开，所选线路也会保存为账号的默认线路。

## 故障排查

连接、加载或播放失败时，打开「错误详情」，选择「复制错误和日志」。用诊断编号可在本地日志中找到同一次故障的记录，包括自动重试和转码回退。对照记录中的 UTC 时间、服务器地址和 HTTP 状态，可进一步查看 Emby 和 Clash 日志。

应用数据目录保留 `diagnostics.jsonl` 和上一份 `diagnostics.previous.jsonl`，每份约 1 MiB。日志记录请求的接口模板和服务器地址，省略账号密码、令牌、代理凭据、请求参数及响应正文。

## 本地开发

使用 Flutter 3.50 和 Dart 3.14。Android 需要 JDK 17、SDK 36 及 Flutter 选用的 NDK。macOS 需要 Xcode 及 CocoaPods，Windows 需要 Visual Studio 的「使用 C++ 的桌面开发」工作负载和 Windows SDK。

```sh
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter run -d macos
flutter run -d windows
flutter run --flavor mobile
flutter run --flavor tv
```

## 构建和发布

在 `pubspec.yaml` 更新 `版本+构建号`。每次正式发布都递增两项，并在各构建机使用同一份源码、锁文件和更新地址。构建脚本需要 Python 3.9 或更新版本。

Android 需要 JDK 17 和 Android SDK。可以用 `ANDROID_HOME` 指定 SDK 路径。macOS 需要 Apple Silicon、Xcode 和 CocoaPods。Windows 需要 x64 Windows、Visual Studio 的 x64 C++ 工具链和 Inno Setup 6。

将已安装的 Flutter SDK 加入 `PATH`，先从 pub.dev 或自有镜像准备锁文件中的 Dart 依赖。发布工具通过本地依赖缓存构建。在对应平台运行以下命令，Windows 使用 `py -3` 代替 `python3`。
Android 发布构建使用 Gradle 离线模式，构建机需提前准备所用的 Gradle 和 Maven 依赖缓存。

```sh
python3 tool/release.py build android --output packages
python3 tool/release.py build macos   --output packages
python3 tool/release.py build windows --output packages
```

Android 生成手机和 TV 各自的 ARM64 和 ARMv7 APK。添加 `--android-x64` 可同时生成 x64 APK。macOS 生成 DMG 和 PKG，Windows 生成 x64 安装包和便携版。若 Inno Setup 安装在自定义位置，可用 `MAOKAI_INNO_SETUP` 指定 `ISCC.exe`。

### 本地原生依赖

构建机可以复用本地缓存。在新机器上，将对应文件从自有镜像复制到同一目录，再为 `build` 指定 `--native-cache <目录>`。工具会用已锁定依赖提供的校验值检查 SQLite 和播放器二进制。

- Android 需要 Gradle Wrapper 指定的发行 ZIP、`libsqlite3.arm.android.so`、`libsqlite3.arm64.android.so`，以及构建机运行 Flutter 测试所需的 SQLite 文件，例如 `libsqlite3.x64.linux.so`。构建 x64 APK 时还要准备对应的 Flutter 引擎依赖和 `libsqlite3.x64.android.so`。
- macOS 需要 `libsqlite3.arm64.macos.dylib` 和 `libmpv-xcframeworks-v0.6.0-macos-universal.tar.gz`。
- Windows 需要 `sqlite3.x64.windows.dll`、`mpv-dev-x86_64-20230924-git-652a1dd.7z` 和 `ANGLE.7z`。

Android 更新沿用已安装版本的签名。使用分发密钥时，设置 `MAOKAI_ANDROID_KEYSTORE`、`MAOKAI_ANDROID_STORE_PASSWORD`、`MAOKAI_ANDROID_KEY_ALIAS` 和 `MAOKAI_ANDROID_KEY_PASSWORD`。macOS 可先签署 `.app`，再用 `build macos --reuse-build` 生成 DMG 和 PKG。设置 `MAOKAI_MACOS_INSTALLER_IDENTITY` 可签署 PKG，完成公证与装订后再发布。[Apple 打包与分发](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

### 分发安装包

将各构建机生成的 `packages/android`、`packages/macos` 和 `packages/windows` 汇总到同一目录，包含各自的 `build.json`。在 `renjiegod/maokai` 创建 `vX.Y.Z` 草稿 Release，按原文件名上传安装包，再发布为正式版。[Maokai Releases](https://github.com/renjiegod/maokai/releases)

使用自有静态文件服务器时，在构建时指定 `--update-url`，再运行下方的发布命令，将 `--root` 设为 `latest.json` 所在的目录。

```sh
python3 tool/release.py publish --packages packages --root /srv/www/maokai --notes release-notes.md
```

`--notes` 可省略。发布脚本先写入 `releases/<版本>+<构建号>/` 和 `SHA256SUMS`，再原子替换 `latest.json`。同一批文件可重试发布。静态服务器应让 `latest.json` 每次重新验证，版本目录可长时间缓存。发布目录也可以通过文件共享提供手动下载。

## 应用更新

本地构建和 GitHub Actions 默认通过 `MAOKAI_UPDATE_REPOSITORY=renjiegod/maokai` 检查公开的 GitHub Releases。Flutter 构建可通过 `--dart-define=MAOKAI_UPDATE_REPOSITORY=owner/repo` 更换仓库。也可通过 `MAOKAI_UPDATE_URL` 或打包参数 `--update-url` 指定静态服务器的 `latest.json`。静态服务器使用 HTTPS，本机回环测试可用 HTTP。现有用户手动安装一次支持应用内更新的版本，后续即可在应用内更新。

Maokai 会在启动时和运行期间检查正式版，也可在「设置 → 关于 Maokai」手动检查。安装包下载后校验大小和 SHA-256，再打开系统安装程序。Windows 便携版会更新到现有目录并保留便携模式。

[开源调研和技术方案](docs/emby-client-technical-proposal.md)
