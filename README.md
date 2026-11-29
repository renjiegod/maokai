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

## 构建

```sh
flutter build apk --release --flavor mobile --split-per-abi
flutter build apk --release --flavor tv --split-per-abi
flutter build macos --release
flutter build windows --release
```

Android 本地构建默认使用开发签名。提供 `MAOKAI_ANDROID_KEYSTORE`、`MAOKAI_ANDROID_STORE_PASSWORD`、`MAOKAI_ANDROID_KEY_ALIAS` 和 `MAOKAI_ANDROID_KEY_PASSWORD` 可启用分发签名。从桌面发布时准备 macOS Developer ID 和公证，或用 Windows 代码签名证书签署程序和安装包。[Apple 公证流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

GitHub Actions 可生成两个 Android flavor 的 APK、macOS arm64 DMG，以及 Windows x64 便携包和 Inno Setup 安装包。视频硬解、HDR、音频直通及图片字幕能力依设备和内核而定。

发布时，在 GitHub 创建指向目标提交的 Release 草稿，再运行「Build release」并填写草稿标签。三个平台的安装包会直接上传到该草稿。

[开源调研和技术方案](docs/emby-client-technical-proposal.md)
