# Emby 客户端开源调研与技术方案

建议用 **Flutter 开发 Android 手机、Android TV、macOS、Windows 四端**，共享账号、媒体库、播放协商和进度上报。Android 手机与 TV 首选 **Kotlin Media3（ExoPlayer）**，桌面首选 **media_kit + libmpv**。电视版有独立的大屏页面和遥控器导航。Android 两端首版支持按 Emby 服务器使用 HTTP 代理，TV 可直接连到同一局域网内电脑上的 Clash。

首版以独立开发、自建 Emby 和电影剧集点播为前提。先在真实电视上验证「通过电脑 Clash 登录、选片、播放、跳转和续播」，再扩展完整媒体库页面。桌面首版支持直连 Emby 地址和用户已有的反代域名，桌面应用内代理列入首版后的增强。

## 开源项目实现调研

源码以 2026 年 11 月 29 日取到的提交为准。提交链接用于定位实现，发布页用于核对产物，设备兼容性由后面的真机矩阵验证。

| 项目 | 可参考的平台和实现 | 许可证 |
| --- | --- | --- |
| **Moonfin** | Flutter，直接支持 Emby 和 Jellyfin。覆盖 Android 手机、TV、macOS、Windows，当前 Android 手机和 TV 共用 APK。[源码快照][moonfin] · [3.1.1 发布包][moonfin-release] | GPL-3.0-or-later。[许可说明][moonfin-license] |
| **Plezy** | Flutter，支持 Emby、Jellyfin、Plex。覆盖手机、TV 和桌面。TV 入口在 Android manifest 中声明。[源码快照][plezy] · [2.26.0 发布包][plezy-release] · [Android manifest][plezy-manifest] | GPL-3.0。[许可说明][plezy-license] |
| **LinPlayer** | Emby 客户端，Go 核心配 Kotlin/Compose 和 C#/Avalonia，发布 Windows、Linux、Android 手机和 TV 包。仓库已归档，README 记录的 TV 状态为页面已接核心、待真电视验收。[源码快照][lin] · [发布包][lin-release] · [平台状态][lin-platforms] | AGPL-3.0。[许可文本][lin-license] |
| **Jellyfin for Android TV** | Jellyfin 官方 TV 客户端。Kotlin + Media3，界面同时有 Compose 和 Leanback。适合研究真实 TV 交互、解码能力探测和播放状态管理。[源码快照][jftv] · [v0.20.1 发布包][jftv-release] · [首页实现][jftv-home] | GPL-2.0。[许可文本][jftv-license] |

Yamby 的公开产品页提供了体验参考。首版优先保留多服务器切换、继续观看、音轨和字幕选择、快进与倍速。移动端手势、字幕偏移、画中画和弹幕适合在点播链路稳定后单独交付。[Yamby 产品页][yamby]

### Moonfin 的服务端适配与平台播放器

- **Emby 协议单独实现。** `server_emby` 封装登录、媒体库和会话 API。播放层把 `DeviceProfile`、码率、起播时间和轨道索引送进 `PlaybackInfo`，再根据选中版本的播放标志走静态文件、`DirectStreamUrl` 或 `TranscodingUrl`，并把解析结果传给进度上报。这个结构适合参考为本项目的 API、取流、播放器三个模块。[协商请求][moonfin-api] · [选源和取流][moonfin-resolver] · [会话上报][moonfin-report]
- **不同平台分别解决视频输出。** 当前提交在 Android 注册 Media3 和 media_kit，按偏好选内核。macOS 主播放用 AetherEngine，Windows HDR 路径有独立 Win32 视频窗口。当前 Android 构建按设备在运行时选手机或 TV 界面。四端共享 Flutter 的前提是给这些原生能力保留扩展点。[播放器注册][moonfin-backends] · [Windows HDR 窗口][moonfin-hdr] · [Android 构建][moonfin-flavors]
- **TV 焦点有显式逻辑。** TV 路由进入和返回时重建初始焦点，首页按行处理方向键、跳过空行并恢复上一张卡片。这里的实现值得用于设计焦点规则，尤其是异步加载和返回列表。[路由焦点][moonfin-route-focus] · [行间导航][moonfin-row-focus]

### Plezy 的协议差异与播放器回退

- **共同协议上加 Emby 分支。** Emby 的继续观看、收藏和已看状态走用户范围的路由。播放时锁定协商所得的 `MediaSourceId`，防止服务器按默认顺序选择另一份文件。代码还专门为缺少 `PlaySessionId` 的 Emby 上报补齐会话 ID。[Emby 路由][plezy-paths] · [版本和字幕组装][plezy-resolution] · [上报字段][plezy-report]
- **播放器回退沿用当前播放意图。** Android 默认 mpv，可切换 ExoPlayer。ExoPlayer 报格式不支持时，插件先校验媒体代次，再把当前位置、暂停状态和外挂字幕交给 mpv。它还为 ExoPlayer 接了独立 libass 字幕层。由此可见，双内核的主要成本在 Surface、轨道语义、状态移交和依赖打包。[播放器工厂][plezy-player] · [原生回退][plezy-fallback] · [libass 字幕层][plezy-ass] · [原生依赖锁定][plezy-build-lock]
- **焦点按稳定键恢复。** 列表中每个项目可按键保留焦点节点，项目被删除后清理节点并提供回退焦点。播放上报另外序列化，合并待发送的进度，避免暂停、停止和下一次起播抢写。[焦点记忆][plezy-focus] · [播放上报状态机][plezy-session]

### LinPlayer 的共享核心和反代兼容

- **Go 核心对外提供 C ABI。** `lp_call` 提交异步命令，`lp_next_event` 取回结果和事件。Kotlin 和 C# 都可以接入，但要分别维护 FFI 绑定、对象生命周期、原生播放器及两套界面。这个项目适合参考 Emby 行为和测试用例。[C ABI][lin-ffi] · [平台实现][lin-platforms]
- **原画策略具有明确边界。** 客户端优先使用 `DirectStreamUrl`，否则构造带 `Static=true` 的流地址，按项目自身策略跳过转码。对反代发生过的拖动故障，代码用小范围 `Range` 请求实测某条路径能否返回 `206`，并保留 `/emby` 前缀差异。对本项目最有价值的是把「能出首帧」和「随机跳转可用」当成两个验收项。[选源与字幕声明][lin-resolve] · [Range 兼容][lin-range]

### Jellyfin Android TV 的遥控器和设备协商

- **设备档案来自实际能力。** 代码组合 MediaCodec、音频输出能力、分辨率和用户设置生成 `DeviceProfile`。取流器独立读取 Jellyfin 的 `PlaybackInfo`，会话服务按播放、暂停、出错、替换和结束事件报告状态。其架构可迁移到 Emby，端点及播放枚举映射按 Emby 实测确定。[设备档案][jftv-profile] · [取流器][jftv-resolver] · [会话事件][jftv-report]
- **播放器按遥控器场景组织。** 控制条以焦点组恢复上次操作位置。控制层可见时返回键先关闭控制层。拖动进度时，按住方向键更新预览位置，松手后才提交 seek。手机和 TV 可以共用播放命令，交互触发规则放在各自的界面里。[控制层][jftv-overlay] · [焦点组][jftv-controls] · [进度栏][jftv-seek]

## 技术选型

| 路线 | 适用条件 | 本项目的判断 |
| --- | --- | --- |
| **Flutter 共享业务与页面，播放器分平台适配** | 单团队交付四端，TV 有专门布局和遥控器导航，支持原生视频输出 | 推荐。参考 Moonfin 和 Plezy 的模块边界，以较小的 Emby 点播范围起步。TV 的 Surface 与焦点集成要最早验证。 |
| Kotlin/Compose 做 Android，桌面用 Flutter 或 Avalonia，共享 Go/Rust 库 | TV 原生 UI 有明确收益，团队能维护两份界面及 FFI | 作为备选。如果 Flutter TV 的页面焦点、键盘和长列表在低配机器持续不达标，再评估独立 Compose TV 界面。 |
| Flutter 全端统一 libmpv | 优先统一解码和 ASS 渲染，需要各端原生包都能稳定维护 | 保留为 Android 的按需后端。电视首版采用 Media3，HTTP 代理可直接接到播放器的网络层，硬解和 Surface 也能用系统 API 观测。 |
| Fork Moonfin 或 Plezy | 已确定按相应 GPL 条款分发，接受多协议、原生依赖与已有产品结构 | 若目标是尽快做可用的开源派生版，可以用同一矩阵先验证原项目。当前方案按独立实现估算，保留商业化或选自己许可证的空间。 |

界面用 Flutter Material 3 和独立的 TV 组件，API 用 Dio 和类型化 DTO，状态用 Riverpod，以 SQLite/Drift 保存必要的非敏感信息。桌面窗口标题栏、菜单、全屏和快捷键由 runner 集成。Android 的 Kotlin 插件封装 Media3 和 OkHttp，Dio 通过平台适配器调用同一个 HTTP 客户端。Flutter 支持列表覆盖目标平台，具体 OS 和 ABI 以首版发布矩阵为准。[Flutter 平台支持][flutter-platforms]

```mermaid
flowchart LR
    Phone["Android 手机与平板"] --> Domain["共享 Dart 业务层"]
    TV["Android TV 大屏界面"] --> Domain
    Desktop["macOS 与 Windows 界面"] --> Domain
    Domain --> API["Emby API 与账户配置"]
    Domain --> Player["播放协商与会话协调"]
    Player --> Android["Android Media3"]
    Player --> MPV["桌面 media_kit 与 libmpv"]
    API --> Route["按服务器保存连接线路"]
    Android --> Route
    Route --> Direct["直连 Emby"]
    Route --> Clash["电脑 Clash 的 HTTP 代理"]
    Clash --> Emby["Emby Server"]
    Direct --> Emby
    MPV --> Direct
```

| 模块 | 职责 |
| --- | --- |
| `emby_api` | 服务探测、登录和用户 Token、元数据、图片、播放协商、按服务器连接线路。DTO 接受空字段和未知枚举。 |
| `playback` | 设备能力档案、接受用户选择并生成播放计划、协调切源和重试、上报会话。播放器 SDK 的事件和轨道用统一类型。 |
| `player_android` / `player_desktop` | 播放表面、音视频和字幕、实际播放位置、错误与诊断。分别实现 Media3 和 media_kit 适配。 |
| `features` | 账号、首页、媒体库、搜索、详情、播放器和设置。共享页面状态，按触摸、桌面、D-pad 提供入口和交互。 |

## Android TV 通过电脑 Clash 播放

### 用户配置

1. 让电脑与电视处在可互访的局域网内。在电脑的 Clash 开启 **允许局域网连接（Allow LAN）**，记录电脑的局域网 IP 和当前配置的 **HTTP Port** 或 **Mixed Port**。电脑防火墙只向可信局域网放行该端口。Mixed 支持 HTTP 和 SOCKS，客户端首版用 HTTP 接入。[Mihomo 局域网监听和认证][mihomo-general] · [Mihomo 端口][mihomo-port]
2. TV 新增 Emby 服务器时填写 Emby 原地址，再选「通过 HTTP 代理」，填入电脑地址，例如 `192.168.1.20:7897`，端口以 Clash 显示为准。代理有 Basic 认证时另填代理账号。保存前用同一线路请求 Emby 的 `/System/Info/Public`，显示探测到的服务器名、服务器版本与失败阶段。
3. 登录后，电视通过 Clash 请求这个 Emby 的海报、视频和字幕。需要确认实际出站时，在 Clash 连接记录查看 Emby 域名匹配的规则和出站。电脑休眠、关机、退出 Clash 或局域网 IP 改变时，电视提示代理不可达，可改地址或显式切到已保存的直连线路。

### 请求怎么走

连接线路由 Emby 地址、代理模式和代理配置组成，归属于服务器。凭据按服务器与账号独立保存。选择线路后把配置固定到当前播放，切换时停止旧会话、关闭旧连接，再以当前位置发起新协商。网络失败时在同一路线上有限重试，界面提供手动切换。一个家庭服务器可以同时保存「家中直连」和「电脑 Clash」两个入口。添加新线路时校验 `ServerId`，HTTPS 地址还要校验证书。用户确认后才关联现有账号。

| 请求来源 | 连接方式 | 验收点 |
| --- | --- | --- |
| Android API、图片、连接测试 | Dio 走 Kotlin 传输适配器。每条线路复用一个 OkHttp client，设置指定的 HTTP 代理或 `Proxy.NO_PROXY`。Basic 认证用 `proxyAuthenticator` 为代理生成 `Proxy-Authorization`，Emby 鉴权随受信的业务请求发送。图片缓存接同一传输层。[OkHttp CONNECT 与代理认证][okhttp-auth] | 登录、首页和海报在 Emby 仅可经代理访问时仍能加载。账号失效和代理认证失败有各自的提示。 |
| Android Media3 播放 | 将同一个 OkHttp client 注入 `OkHttpDataSource.Factory` 与 `DefaultMediaSourceFactory`，给原文件、HLS 清单和分片、重定向和 Range 请求使用。外挂字幕走该 DataSource 或由业务客户端取回。视频数据在原生层传输。[Media3 网络栈][media3-network] · [OkHttp DataSource][media3-okhttp] | 在 Emby 仅可经代理访问时，HLS 变体清单、分片、适用时的密钥、外挂字幕和跳转逐项通过。 |
| macOS / Windows | 首版 API 与图片走 Dio/`HttpClient`，媒体经 libmpv 直连。桌面代理后续按指定 libmpv/FFmpeg 构建验证 HTTPS、HLS 子请求与重定向。若原生网络层做不到统一路由，则由进程内的回环媒体服务把播放器请求转给受控 HTTP 客户端。[Dart 网络代理][dart-proxy] · [mpv 网络选项][mpv-network] | 代理开关在该平台的 API、图片和媒体流均通过后开放。 |

**代理内核的选择。** 手机和电视只消费电脑 Clash 已提供的标准代理入口，由电脑管理节点、订阅和出站规则。这个方案无需系统级 VPN 权限，电视端只需安装 Emby 客户端。电脑离线场景可通过另一条可达的 Emby HTTPS 入口覆盖，例如已部署的服务端反代。该入口需通过 Range、HLS、反代子路径和 TLS 验收。

**桌面代理的风险。** mpv 手册对旧网络路径的 `--http-proxy` 写明了 HTTPS 目标限制，新文档另有 libcurl 后端。桌面插件打包的具体 libmpv 构建及 HLS 嵌套请求决定实际表现。回环实现只在这个限制触发时评估，绑定 `127.0.0.1`，通过短时会话 ID 映射本次协商过的 URL，透传 `Range`、`206`、`Content-Range` 并流式传输。HLS 清单中的变体、分片和密钥 URI 也要走同一个回环入口，限制上游地址并在关闭播放器时失效。[mpv 网络后端][mpv-network] · [Windows 插件绑定的 libmpv 构建][mediakit-win-build]

**诊断与验收。** 区分 TV 连不到电脑端口、代理 `407`、CONNECT 或上游超时、Emby TLS 验证失败、Emby `401/403` 和播放器解码失败。使用 HTTPS Emby 时，客户端通过 CONNECT 隧道访问 Emby，并独立校验 Emby 证书。用 Clash 日志核对隧道目标和命中的出站，用客户端和 Emby 访问日志核对 API、字幕与分片。关闭 Clash 后刷新或 seek 触发新请求，验证界面报告代理不可达。恢复 Clash 后验证同路续播。测试日志和导出文件对 Emby Token、代理凭据、带鉴权参数的 URL 脱敏。

## Emby 接口和数据模型

| 能力 | 首版接口和要点 |
| --- | --- |
| 探测与登录 | `GET /System/Info/Public` 拿服务端 ID 与版本。用 `POST /Users/AuthenticateByName` 和 `Username/Pw` 登录，带客户端身份头。登录后用 `X-Emby-Token` 调 API。稳定的随机 `DeviceId` 保存在本次安装内。主动退出调用 `POST /Sessions/Logout`，受信 API 的 `401` 提示重新登录，`403` 显示权限问题。[Emby 用户认证][emby-auth] · [服务发现接口][emby-system] |
| 浏览、继续观看和搜索 | `GET /Users/{UserId}/Views`、`GET /Users/{UserId}/Items` 和 `GET /Users/{UserId}/Items/Resume`。按 `ParentId`、`IncludeItemTypes`、`StartIndex/Limit` 分页，搜索走 `SearchTerm`。从服务端 `UserData` 读取续播、已看及收藏状态。[Views][emby-views] · [Items 与 Resume][emby-items] |
| 详情、剧集与图片 | 详情使用用户范围的条目接口，剧集从 `/Shows/{Id}/Seasons` 和 `/Shows/{Id}/Episodes` 获取。图片通过 `/Items/{Id}/Images/{Type}`，优先提供尺寸和图片 tag 做版本缓存。[用户媒体库][emby-library] · [剧集][emby-shows] · [图片][emby-images] |
| 取流和状态 | `POST /Items/{Id}/PlaybackInfo`，返回 `MediaSources` 和 `PlaySessionId`。向 `/Sessions/Playing`、`/Sessions/Playing/Progress`、`/Sessions/Playing/Stopped` 上报。结束无需保留的 HLS 转码时用 `DELETE /Videos/ActiveEncodings` 清理指定 `DeviceId` 和 `PlaySessionId`。[PlaybackInfo][emby-playback] · [播放上报][emby-checkins] · [转码清理][emby-encoding-stop] |

- **地址归一化。** 保存用户配置的访问地址和验证后的 API 基址。官方路径为 `/emby/{apipath}`，接入测试覆盖普通主机名和反代子路径。解析 API 返回的相对流地址、重定向和字幕地址时保留正确的路径与查询参数。已保存的 Token 只随验证过的服务器线路发送。同源播放器请求优先用头传 Token，需用 URL 凭据的兼容分支按目标限制。图像、HLS 和字幕跨源重定向时也校验目标和凭据策略。[Emby API 入口][emby-api] · [用户令牌作用域][emby-auth]
- **本地存储。** 服务器、线路和账号分开建表，账号以 `ServerId + UserId` 隔离，条目和用户状态再加 `ItemId`。Token 与代理密码保存在系统安全存储，应用只保留普通非敏感设置和媒体缓存。用户登录密码仅用于认证请求。海报缓存分账号，并以尺寸、类型和图片 tag 作为缓存键的一部分。服务器切换时取消旧请求并丢弃晚到结果。
- **自建网络兼容。** 局域网 HTTP 可作为用户明确选择的线路，远程入口优先用 HTTPS。对 Android 的明文网络策略做真机验证。按账号区分失效证书、用户令牌撤销与网络不可达，避免把非 Emby 域名的 `401` 当成 Emby 账号失效。

## 播放器与会话设计

1. **生成设备档案。** 按当前内核、视频输出、硬解能力和音频路由填入 `DirectPlayProfiles`、`TranscodingProfiles`、`CodecProfiles` 和 `SubtitleProfiles`。容器、编解码器、profile/level、位深、分辨率、音频声道和字幕呈现方式共同决定是否可播。Android 在连接 HDMI 或更换音频输出时更新下次协商所用能力。最低转码输出先验证 HLS H.264/AAC。默认播放策略为原画优先并允许服务器降级，用户可选「仅原画」。[Emby DeviceProfile][emby-playback] · [Media3 格式支持][media3-formats]
2. **明确播放计划。** 带当前 `UserId`、选定的 `MediaSourceId`、`StartTimeTicks`、码率上限、音轨和字幕偏好及允许的播放方式请求 `PlaybackInfo`。有用户指定的媒体版本时以它为准，版本下线时提示重选。计划保留媒体地址、鉴权范围、播放方式、会话 ID、分轨与时间轴信息。原文件可用带 `Static=true` 的视频流接口，带上已选的源和播放会话。服务端产生的 HLS 地址保留参数，校验地址与响应中的会话 ID 并沿用到后续回报。[Emby PlaybackInfo][emby-playback] · [视频流参数][emby-video]
3. **区分传输方式与报告枚举。** 诊断记录原文件、重封装、音视频转码或烧录字幕，音频单独转码时标示视频是否仍直拷。Emby 的文档把原文件经 HTTP 返回称为 Direct Stream，Moonfin 在 `SupportsDirectPlay` 分支用静态 HTTP 地址并报告 DirectPlay。接口枚举与实际流类型分别存储，首轮按两版 Emby 的播放面板和服务端日志冻结映射。`DirectStreamUrl`、`TranscodingUrl` 的字段名都不能单独证明流是否重编码。[Emby 播放术语][emby-guidelines] · [静态视频流][emby-video] · [Moonfin 分支][moonfin-resolver]
4. **把换轨、seek 和重试交给协调器。** 原文件通过播放器和 HTTP Range seek，普通音轨和内嵌字幕优先用本地换轨。HLS 时间轴使用播放器的实际可跳转范围，必须重开流时，带当前片源的绝对时间重新协商并释放旧编码。内嵌、外挂、烧录三种字幕分开处理。轨道用源内 `MediaStream.Index` 和引擎 track ID 映射，设置记忆优先存语言、类型与 forced 标记，避免把上一集的轨道序号直接套到下一集。UI 的「关闭字幕」映射成明确的字幕选择状态。
5. **控制回退次数和边界。** 播放尝试按代次取消，忽略上一条流的迟到事件。网络超时先有限重试原线路，确认解码或容器不支持时才按用户策略改用协商出的兼容流。若未来接 Android mpv，则在确有格式覆盖收益且代理行为通过时，允许同片源同位置切换一次。账号、权限或 TLS 失败直接给出对应原因。

**上报时序。** 确认媒体开始实际播放后发 Started，播放中约每 10 秒发 Progress，暂停、恢复、完成跳转和切轨立即追加相应上报。切集、退出和结束时为旧会话发送 Stopped。所有报告持有当前账号、`ItemId`、`MediaSourceId`、`PlaySessionId`，时间用片源位置换算为 `PositionTicks = milliseconds × 10000`。按会话串行发送，连续心跳只保留最新位置，终止后丢弃旧心跳。本地只保留最近续播点以应对断网和进程退出，重连时读取服务器用户数据，已有新会话时优先用其状态。跨端续播以服务器确认后的数据为准。[Emby 上报时机和字段][emby-checkins]

| 形态 | 视频输出 | 第一阶段验收重点 |
| --- | --- | --- |
| Android 手机和 TV | Media3 优先使用 `SurfaceView`，先验证 Flutter 控件与原生 Surface 共存。若图层、焦点或返回栈不稳定，用同一个 Kotlin 插件打开原生全屏播放 Activity，退出时把结果还给 Dart 协调器。[Media3 Surface][media3-surface] · [Flutter Platform Views][flutter-views] | 低配 TV 上的 H.264 与可硬解 HEVC，AC3/E-AC3 实机能力，内嵌及外挂文本字幕，原画与 HLS、通过电脑 Clash 起播和 seek。 |
| macOS / Windows | media_kit 调用 libmpv 并嵌到 Flutter 窗口。先验硬解及 4K 稳定度，macOS 验证 GPU/显示输出；Windows 插件当前 ANGLE 路径建的是 8 位 BGRA 纹理，HDR 直出另评估原生窗口与交换链。[media_kit 渲染实现][mediakit] · [Windows 纹理代码][mediakit-texture] | 普通 SDR、HEVC 以及 ASS/PGS 样本实播，窗口缩放、全屏、键盘、媒体键和清理原生资源。HDR 片源在 SDR 设备按实测提供色调映射。 |

**字幕和高级音视频能力。** SRT/VTT 以及常见内嵌字幕先做。ASS 的基本解码和含外挂字体、复杂排版的样式保真分别验收，PGS 验证实际位图显示。Android 样式保真有缺口时评估 libass 或允许烧录，烧录需服从用户的转码策略。HDR10 直出、Dolby Vision 不同 profile、TrueHD/DTS-HD 直通取决于解码器、播放器、Surface、电视和功放，逐设备公布能力。服务器能返回文件、客户端能解码和电视实际触发 HDR 是三项验收。[Media3 格式与 HDR][media3-formats] · [Emby TV 设备兼容说明][emby-tv] · [Plezy 独立 ASS 层][plezy-ass]

## TV 交互与多端交付

- **电视。** 用首页横排、媒体库网格、详情页和全屏播放器组成遥控器流程。为路由、内容行和弹窗设置独立焦点范围，用条目 ID 记录焦点，返回时先滚动到此条目，等待挂载后恢复焦点。图片加载时保留卡片尺寸。方向键长按的速度、有无焦点候选、按返回键关闭弹层、键盘收起、连续 seek 及快速切服务器都要实机验证。TV 入口声明 Leanback、banner 和触摸屏选配。首版先用系统键盘配置服务器及代理地址，扫码录入可随后加。[Android TV 质量要求][tv-quality] · [Flutter Focus][flutter-focus]
- **手机和平板。** 支持触摸操作、横竖屏与全屏返回。来电、音频焦点、后台切换与锁屏按各自生命周期处理。平板按宽度调整详情和媒体库布局。
- **桌面。** 支持可调整窗口、鼠标和键盘、系统全屏、从睡眠恢复和 HDMI 热插拔。Windows 首验 x64 的 Windows 11，Windows 10/ARM64 另行验收。macOS 仅支持运行 macOS 13 或更新版本的 Apple Silicon Mac。
- **构建。** Android 手机和 TV 使用同一代码库，建议独立 `mobile/tv` flavor 便于 TV 的 manifest、安装验收和包分发。最低先定 Android 8.0（API 26），TV 同时验证 `arm64-v8a` 和 `armeabi-v7a`，手机先验 `arm64-v8a`。打包检查全部 native 库的 16 KB 页兼容。macOS 出签名与公证的 DMG，Windows 出签名安装包并在干净机器检查运行库和视频依赖。以对应 runner 构建、签名并生成可追溯的依赖清单。[Android 16 KB](https://developer.android.com/guide/practices/page-sizes) · [macOS 公证](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- **许可证与二进制。** media_kit 包装层使用 MIT，随包的 libmpv、FFmpeg、libass 及其他库分别核对实际构建清单。锁定源代码版本、编译选项和产物校验值，选择与分发目标相符的构建，并准备相应许可文本和源代码提供方式。若选择 fork 或复用 GPL/AGPL 项目代码，在引入前确定衍生应用的分发条件。[media_kit 许可][mediakit-license] · [mpv 许可][mpv-license] · [FFmpeg 许可与构建选项][ffmpeg-license]

## 开发顺序和验收

| 阶段 | 交付物 | 完成条件 |
| --- | --- | --- |
| **第 1 阶段，播放原型** | Flutter 最小入口、一个 Android Media3 Surface、一个桌面 libmpv 窗口、Emby 登录和一部影片。先接电脑 Clash。 | 真电视用遥控器从连接页进入播放器。经 Clash 播放原文件和指定低码率 HLS，加载外挂字幕，能跳到片中并在另一个客户端看到续播。macOS、Windows 均完成可打包起播。 |
| **第 2 阶段，四端首版** | 多服务器和账号、继续观看、电影剧集、搜索、详情、收藏、字幕音轨、倍速、连播和错误提示。完善触摸、桌面、TV 交互。 | 全部端跑同一个 Emby 样本集。TV 和手机通过代理测试，桌面直连通过。账户切换、断网、字幕换轨及恢复进度能重复验证。各端用接近发布的包在干净设备安装。 |
| **第 3 阶段，兼容性和增强** | 桌面应用内代理、复杂 ASS/HDR 和多声道能力、片头跳过、字幕偏移、PiP、多线路便利功能，再评估 STRM、直播和弹幕。 | 每项独立验收。代理跑通各子请求和断代理用例后开放，HDR 和音频直通按设备及格式公布。 |

按一名有 Flutter 和原生开发经验的工程师估算，首个原型留 1–2 周，四端首版总计约 6–9 周。估算前提是能拿到代表性电视、Mac 和 Windows 机器，首版使用单 Android 播放后端。若电视需要独立原生界面或第二内核，原型完成后按故障证据重估。

| 验证维度 | 样本与通过条件 |
| --- | --- |
| **Emby 版本和服务部署** | 建议固定 `4.10.2.0` 和 `4.9.5.0` 做集成，另用 HTTPS 反代子路径完成同一套测试。低于这两个快照的版本根据兼容需求补测。自动测试覆盖 DTO、会话顺序、URL 解析、隔离账号、路由与播放回退。[4.10.2.0 发布][emby-release] · [4.9.5.0 发布][emby-prev-release] |
| **容器与格式** | MP4 H.264/AAC、MKV HEVC Main10、多版本条目、多音轨、内嵌及外挂 SRT/ASS、嵌入 PGS。运行时收集首帧时间、解码器、丢帧、音画偏差、转码方式和原因。用确定支持 HEVC 的电视跑 30 分钟样本并反复 seek。Dolby Vision、TrueHD/DTS-HD 用作兼容性探测。 |
| **原画与转码** | 原文件流通过 Range 发起片中跳转。测试强制低码率、单独音频不兼容和字幕需要烧录的案例，由 Emby 管理页、服务端转码日志与客户端播放器共同确认每条路径。关闭播放器后检查对应转码会话清理。 |
| **电脑代理** | 使用用户真实拓扑的同类设备，保留一条仅代理可达的 Emby 测试线路。测代理端口错误、`407`、电脑睡眠、Clash 规则选错、HTTPS 重定向与多分片 HLS。检查业务 API、图片、视频、字幕、续播进度都经同一线路。 |
| **遥控器和状态** | 两台真电视或盒子覆盖一台较低配置设备。仅用遥控器完成录入、浏览、搜索、起播、快进、换轨、退出和同一条目回焦。反复进出播放器和重启设备，确保上次进度、登录状态及焦点可以恢复。 |

[yamby]: https://play.google.com/store/apps/details?hl=zh&id=com.hush.yamby
[moonfin]: https://github.com/Moonfin-Client/Moonfin-Core/tree/d2fd18d90105ffe0dc854e423dc7c30e58700882
[moonfin-release]: https://github.com/Moonfin-Client/Moonfin-Core/releases/tag/3.1.1
[moonfin-license]: https://github.com/Moonfin-Client/Moonfin-Core/blob/d2fd18d90105ffe0dc854e423dc7c30e58700882/README.md#L224-L229
[moonfin-api]: https://github.com/Moonfin-Client/Moonfin-Core/blob/d2fd18d90105ffe0dc854e423dc7c30e58700882/packages/server_emby/lib/src/api/emby_playback_api.dart#L72-L105
[moonfin-resolver]: https://github.com/Moonfin-Client/Moonfin-Core/blob/d2fd18d90105ffe0dc854e423dc7c30e58700882/packages/playback_emby/lib/src/emby_media_stream_resolver.dart#L244-L318
[moonfin-report]: https://github.com/Moonfin-Client/Moonfin-Core/blob/d2fd18d90105ffe0dc854e423dc7c30e58700882/packages/playback_emby/lib/src/emby_play_session_service.dart#L12-L74
[moonfin-backends]: https://github.com/Moonfin-Client/Moonfin-Core/blob/d2fd18d90105ffe0dc854e423dc7c30e58700882/lib/di/modules/playback_module.dart#L386-L443
[moonfin-hdr]: https://github.com/Moonfin-Client/Moonfin-Core/blob/d2fd18d90105ffe0dc854e423dc7c30e58700882/windows/runner/hdr_video_window.cpp#L12-L41
[moonfin-flavors]: https://github.com/Moonfin-Client/Moonfin-Core/blob/d2fd18d90105ffe0dc854e423dc7c30e58700882/android/app/build.gradle.kts#L50-L84
[moonfin-route-focus]: https://github.com/Moonfin-Client/Moonfin-Core/blob/d2fd18d90105ffe0dc854e423dc7c30e58700882/lib/ui/navigation/focus_route_observer.dart#L8-L65
[moonfin-row-focus]: https://github.com/Moonfin-Client/Moonfin-Core/blob/d2fd18d90105ffe0dc854e423dc7c30e58700882/lib/util/focus/row_focus_coordinator.dart
[plezy]: https://github.com/edde746/plezy/tree/b3d4e66da12e340c8653c777f85aef5bb777ad97
[plezy-release]: https://github.com/edde746/plezy/releases/tag/2.26.0
[plezy-license]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/README.md#L326-L328
[plezy-manifest]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/android/app/src/main/AndroidManifest.xml#L76-L98
[plezy-paths]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/lib/services/media_browser_paths.dart#L46-L71
[plezy-resolution]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/lib/services/jellyfin_client/parts/playback.dart#L375-L448
[plezy-report]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/lib/services/jellyfin_client/parts/playback.dart#L1065-L1117
[plezy-player]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/lib/mpv/player/player.dart#L397-L429
[plezy-fallback]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/android/app/src/main/kotlin/com/edde746/plezy/exoplayer/ExoPlayerPlugin.kt#L1431-L1465
[plezy-ass]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/android/app/src/main/kotlin/com/edde746/plezy/exoplayer/ExoPlayerCore.kt#L842-L904
[plezy-build-lock]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/mpv-build.lock.json
[plezy-focus]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/lib/focus/focus_memory_tracker.dart
[plezy-session]: https://github.com/edde746/plezy/blob/b3d4e66da12e340c8653c777f85aef5bb777ad97/lib/services/playback_report_session.dart#L55-L240
[lin]: https://github.com/zzzwannasleep/LinPlayer/tree/78af5215aaa7b9e3f81014b090d8d55cbabf11c0
[lin-release]: https://github.com/zzzwannasleep/LinPlayer/releases/tag/v1.1.0-build791
[lin-license]: https://github.com/zzzwannasleep/LinPlayer/blob/78af5215aaa7b9e3f81014b090d8d55cbabf11c0/LICENSE
[lin-platforms]: https://github.com/zzzwannasleep/LinPlayer/blob/78af5215aaa7b9e3f81014b090d8d55cbabf11c0/README.md#L27-L37
[lin-ffi]: https://github.com/zzzwannasleep/LinPlayer/blob/78af5215aaa7b9e3f81014b090d8d55cbabf11c0/core/ffi/main.go#L199-L247
[lin-resolve]: https://github.com/zzzwannasleep/LinPlayer/blob/78af5215aaa7b9e3f81014b090d8d55cbabf11c0/core/emby/playback.go#L43-L165
[lin-range]: https://github.com/zzzwannasleep/LinPlayer/blob/78af5215aaa7b9e3f81014b090d8d55cbabf11c0/core/emby/playback.go#L281-L379
[jftv]: https://github.com/jellyfin/jellyfin-androidtv/tree/a99953e542c5680dd1911611cab891e21d54a755
[jftv-release]: https://github.com/jellyfin/jellyfin-androidtv/releases/tag/v0.20.1
[jftv-license]: https://github.com/jellyfin/jellyfin-androidtv/blob/a99953e542c5680dd1911611cab891e21d54a755/LICENSE
[jftv-home]: https://github.com/jellyfin/jellyfin-androidtv/blob/a99953e542c5680dd1911611cab891e21d54a755/app/src/main/java/org/jellyfin/androidtv/ui/home/HomeFragment.kt#L41-L76
[jftv-profile]: https://github.com/jellyfin/jellyfin-androidtv/blob/a99953e542c5680dd1911611cab891e21d54a755/app/src/main/java/org/jellyfin/androidtv/util/profile/deviceProfile.kt#L97-L163
[jftv-resolver]: https://github.com/jellyfin/jellyfin-androidtv/blob/a99953e542c5680dd1911611cab891e21d54a755/playback/jellyfin/src/main/kotlin/mediastream/JellyfinMediaStreamResolver.kt#L27-L117
[jftv-report]: https://github.com/jellyfin/jellyfin-androidtv/blob/a99953e542c5680dd1911611cab891e21d54a755/playback/jellyfin/src/main/kotlin/playsession/PlaySessionService.kt#L32-L80
[jftv-overlay]: https://github.com/jellyfin/jellyfin-androidtv/blob/a99953e542c5680dd1911611cab891e21d54a755/app/src/main/java/org/jellyfin/androidtv/ui/player/base/PlayerOverlayLayout.kt#L45-L71
[jftv-controls]: https://github.com/jellyfin/jellyfin-androidtv/blob/a99953e542c5680dd1911611cab891e21d54a755/app/src/main/java/org/jellyfin/androidtv/ui/player/video/VideoPlayerControls.kt#L50-L119
[jftv-seek]: https://github.com/jellyfin/jellyfin-androidtv/blob/a99953e542c5680dd1911611cab891e21d54a755/app/src/main/java/org/jellyfin/androidtv/ui/base/Seekbar.kt#L118-L143
[emby-api]: https://dev.emby.media/doc/restapi/index.html
[emby-auth]: https://dev.emby.media/doc/restapi/User-Authentication.html
[emby-system]: https://dev.emby.media/reference/RestAPI/SystemService.html
[emby-views]: https://dev.emby.media/reference/RestAPI/UserViewsService.html
[emby-items]: https://dev.emby.media/reference/RestAPI/ItemsService.html
[emby-library]: https://dev.emby.media/reference/RestAPI/UserLibraryService.html
[emby-shows]: https://dev.emby.media/reference/RestAPI/TvShowsService.html
[emby-images]: https://dev.emby.media/reference/RestAPI/ImageService.html
[emby-playback]: https://dev.emby.media/reference/RestAPI/MediaInfoService/postItemsByIdPlaybackinfo.html
[emby-checkins]: https://dev.emby.media/doc/restapi/Playback-Check-ins.html
[emby-encoding-stop]: https://dev.emby.media/reference/RestAPI/HlsSegmentService/deleteVideosActiveencodings.html
[emby-guidelines]: https://dev.emby.media/doc/restapi/Playback-Guidelines.html
[emby-video]: https://dev.emby.media/doc/restapi/Video-Streaming.html
[emby-tv]: https://github.com/EmbySupport/Emby.Docs/blob/master/Android-TV.md
[emby-release]: https://github.com/MediaBrowser/Emby.Releases/releases/tag/4.10.2.0
[emby-prev-release]: https://github.com/MediaBrowser/Emby.Releases/releases/tag/4.9.5.0
[mihomo-general]: https://wiki.metacubex.one/en/config/general/
[mihomo-port]: https://wiki.metacubex.one/en/config/inbound/port/
[dart-proxy]: https://api.dart.dev/dart-io/HttpClient/findProxy.html
[okhttp-auth]: https://github.com/square/okhttp/blob/master/okhttp/src/commonJvmAndroid/kotlin/okhttp3/Authenticator.kt#L27-L56
[media3-network]: https://developer.android.com/media/media3/exoplayer/network-stacks
[media3-okhttp]: https://developer.android.com/reference/androidx/media3/datasource/okhttp/OkHttpDataSource.Factory
[media3-formats]: https://developer.android.com/media/media3/exoplayer/supported-formats
[media3-surface]: https://developer.android.com/media/media3/ui/surface
[flutter-platforms]: https://docs.flutter.dev/reference/supported-platforms
[flutter-focus]: https://docs.flutter.dev/ui/interactivity/focus
[flutter-views]: https://docs.flutter.dev/platform-integration/android/platform-views
[tv-quality]: https://developer.android.com/docs/quality-guidelines/tv-app-quality
[mediakit]: https://github.com/media-kit/media-kit/blob/16ea5564266ae7e6a53df62c6cff4ba69e9288d9/README.md#implementation
[mediakit-license]: https://github.com/media-kit/media-kit/blob/16ea5564266ae7e6a53df62c6cff4ba69e9288d9/LICENSE
[mediakit-texture]: https://github.com/media-kit/media-kit/blob/16ea5564266ae7e6a53df62c6cff4ba69e9288d9/media_kit_video/windows/angle_surface_manager.cc#L192-L202
[mediakit-win-build]: https://github.com/media-kit/media-kit/blob/16ea5564266ae7e6a53df62c6cff4ba69e9288d9/libs/windows/media_kit_libs_windows_video/windows/CMakeLists.txt#L67-L89
[mpv-network]: https://mpv.io/manual/master/#network-backend-libcurl
[mpv-license]: https://github.com/mpv-player/mpv/blob/master/Copyright
[ffmpeg-license]: https://ffmpeg.org/legal.html
