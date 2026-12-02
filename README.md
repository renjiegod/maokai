# Maokai

面向自建 Emby 的电影和剧集客户端，支持 Android 手机、Android TV、搭载 Apple Silicon 的 Mac（macOS 13 或更新版本）和 Windows。Android 手机和 TV 默认使用 Media3（ExoPlayer），也可改用 mpv；桌面使用 libmpv。项目采用原创界面。

## 浏览、搜索和收藏

- **首页**：精选轮播、继续观看（显示剩余时间，长按或右键可标为已看、从继续观看中移除）、剧集「接着看」、各媒体库的最近添加、可「换一批」的随便看看。某一行载入失败时只在该行显示重试。
- **媒体库**：按全部、继续播放、收藏、合集、类型、演员、文件夹分类浏览。排序支持名称、加入时间、更新时间、发行年份、首播日期、评分、影评评分、时长、播放时间、播放次数和随机，每个媒体库记住上次的排序。筛选可按播放状态、分辨率、评分、类型和年份组合，点「确定」后生效。「随机抽卡」从当前媒体库随机翻出 1、3 或 5 部影片；文件夹页可用「跳转到」回到上级目录。
- **详情页**：显示分级、评分、时长、预计结束时间、类型和工作室（可点击查看同类影片）、演职员、相似推荐和媒体信息（分辨率、HDR、音轨、字幕、文件大小和路径）。剧集页按服务器记录给出「继续观看 S1E3」，分集可单独标记已看；合集页列出其中的影片。海报上的「中字」表示带中文字幕。
- **豆瓣和 IMDb**：电影、剧集和单集的详情页显示豆瓣评分和 IMDb 评分、评价人数，以及豆瓣 Top250、IMDb Top 250 等榜单名次。按服务器记录的 IMDb 编号（服务器装了豆瓣插件时直接用豆瓣编号）查找豆瓣条目，没有编号时按片名和年份查找，对不上就不显示。豆瓣按季评分，剧集页显示当前所选季的评分，单集页显示所在季的豆瓣评分和这一集的 IMDb 评分。服务器没有简介时用豆瓣简介。手机和电脑上点评分或「外部链接」打开豆瓣、IMDb、TMDb 等页面，电视上只显示编号。查询结果在本机保存几天，可在「设置 → 详情页」关闭。
- **详细资料**：列出中文名或原名、又名、导演、编剧、国家/地区、语言、上映或首播日期、完结日期和加入时间，没有的项由豆瓣补上；标签可点击查看带同一标签的影片。
- **剧照**：电影、剧集和单集有自己的背景图、缩略图或截图时，详情页显示「剧照」一行（季页面显示所属剧集的剧照），点开全屏查看，顶部显示「3 / 12」。手机左右滑动切换，双指或双击放大；电视用遥控器左右键、电脑用方向键或两侧箭头切换。先显示小图，原图下载后自动替换。返回键（电脑上是 Esc）只关闭查看器，焦点回到最后看的那张。
- **演员页**：简介、生卒信息和作品列表，作品可按类型筛选、按年份/名称/评分排序或输入关键词过滤。
- **搜索**：保留每个账号的搜索历史，结果按电影、剧集、合集、单集和演员分组。登录了多台 Emby 时可打开「所有服务器」：同时搜索选中的服务器，同一影片按 TMDb/IMDb/TVDb 编号或片名加年份合并，点开时选择要播放的服务器。
- **收藏**：按类型或演员查看收藏，可排序；「观看记录」按播放时间列出看过的影片和剧集。

## 播放器

- **章节**：显示章节截图并高亮当前章节，点选即跳转。从列表进入、缺少章节数据的影片会在开播后补取一次详情，片头跳过和片尾识别也随之可用。
- **选集**：在播放器里列出播放队列中的剧集，标出正在播放和已看过的分集，点选直接切换。
- **睡眠定时**：15、30、45、60、90 分钟或「播完本集」，按钮上显示剩余时间。到点后暂停并提示「睡眠定时已暂停播放」；如果正好在切换下一集，下一集会以暂停状态打开。
- **画面比例**：适应画面、填充裁切、拉伸铺满，桌面版和 Android 的 mpv 内核另有强制 16:9 和强制 4:3。切换剧集后保持所选比例。
- **Anime4K 超分**（mpv）：用 [Anime4K](https://github.com/bloc97/Anime4K) 修复并放大动画画面，适合动画，不适合真人影视。有模式 A、B、C 和快速、高质量两档画质，默认快速，手机和电视建议用快速。在「设置 → 播放 → Anime4K 超分」开启后每次播放自动使用；播放中点工具栏的「Anime4K 超分」可只为当前影片换模式或关闭。电脑版和 Android 的 mpv 内核可用；用 ExoPlayer 播放时按钮提示「需要 mpv 内核」，可直接切换到 mpv 从当前进度继续。超分很吃 GPU，可能掉帧、发热和更耗电；Android 开启时改用复制模式的硬件解码。着色器来自 Anime4K v4.0.1（bloc97，MIT 许可证，见 `assets/anime4k/LICENSE`）。
- **播放内核**（仅 Android）：在「设置 → 播放 → 播放内核」选择 ExoPlayer（默认）或 mpv。mpv 优先用 MediaCodec 硬件解码，设备不支持时自动改用软件解码，可直接播放 DTS、TrueHD、AV1 等更多格式，并完整渲染 ASS 特效字幕和 PGS 图形字幕；不支持画中画。播放中可点工具栏的「播放内核」只为当前影片切换，从当前进度继续，不改默认设置。ExoPlayer 无法打开或解码片源时，错误提示里有「用 mpv 重试」。
- **耳机和来电**（Android）：拔出耳机或蓝牙耳机断开时暂停，其他应用开始播放时也会暂停。来电响铃、语音助手等临时占用声音时暂停，结束后自动继续；通知提示音响起时临时调低音量。ExoPlayer 和 mpv 内核表现相同。
- **倍速**：0.25× 到 3×。
- **手机手势**（仅 Android 手机）：双击左侧或右侧快退、快进 10 秒，连续双击会累加；双击中间暂停或继续；长按临时 2 倍速；左右滑动拖动进度；左半边上下滑动调节屏幕亮度，退出播放器后恢复系统亮度；右半边上下滑动调节播放器音量（不改系统音量）。
- **进度条缩略图**：拖动进度条或手机左右滑动时，在目标位置上方显示那一刻的画面。电视上用遥控器左右键在进度条上选位置时同样显示，停按约 1 秒或按确认键后跳转，按返回键取消；控制栏收起时按左右键也会先打开进度条预览。缩略图由 Emby 生成，需要在媒体库设置中开启视频预览缩略图并等服务器提取完成。开播几秒后在后台下载，不影响起播；没有缩略图时照常快进快退。离线下载和网络存储的视频没有缩略图。默认开启，可在「设置 → 播放 → 进度条缩略图」关闭。
- **字幕时间线**：向 Emby 请求转换后的文字字幕，支持 SRT、WebVTT 和 ASS。列表跟随播放进度（已计入字幕偏移），点某一句跳到对应位置，可搜索、可切换字幕轨，默认选当前显示的字幕，其次是中文字幕。横屏时显示在画面旁边，竖屏手机显示在画面下方；PGS 等图片字幕没有文字，会给出说明。
- **弹幕**：默认关闭，在播放器工具栏或「设置 → 弹幕与字幕」打开。使用弹弹play 兼容接口（默认 `https://api.dandanplay.net`，也可填自建的 danmu_api 地址）；官方服务器需要自行申请 AppId 和 AppSecret，密钥保存在系统安全存储中，留空时不签名。按剧名和集数自动匹配，也可手动搜索作品和分集，手动选择会按剧记住。可调时间偏移（±5 秒，可保存为本剧默认）、字号、速度、不透明度、显示区域、密度、防重叠和屏蔽词。弹幕只显示在画面范围内，随暂停、跳转和倍速变化。
- **在线字幕**：在字幕菜单或工具栏打开「在线字幕」，同时搜索 Emby 服务器的字幕插件、迅雷和 SubtitleCat，按匹配度排序。下载的字幕（支持 ZIP，GBK、Big5、UTF-16 自动转为 UTF-8）按条目保存在本机，可设为首选（下次播放自动加载）、调整偏移或删除，字幕时间线也会显示它。可在设置中开启自动下载：仅在没有显示字幕时下载匹配度很高的字幕。Android 加载外挂字幕时会从当前位置重新打开片源。
- **字幕样式**：在「设置 → 弹幕与字幕 → 字幕样式」调整字号（50%–200%）、位置（最多上移 30%）、文字颜色、边框（描边、阴影或半透明背景）和粗体，有实时预览，可一键恢复默认；播放时在字幕菜单选「字幕样式…」可直接调字号和位置，立即生效。样式只保存在本机，播放 Emby 影片、离线下载、网络存储和 DLNA 投屏时都会使用。Android 上 ASS 特效字幕保留自带的颜色等样式，只跟随字号（mpv 内核也跟随位置）；PGS 等图形字幕只在 mpv 内核中跟随字号和位置；ExoPlayer 中字号不是 100% 时，字幕自带的字号不再生效。
- **下一集提示**：播到后半段名为「片尾」或 Credits 的章节时（没有这类章节则在结束前 30 秒）显示下一集卡片，可立即播放或取消。开启自动连播时倒计时 10 秒后自动播放；往回拖到片尾之前，卡片会重新出现。电视上按确认键播放下一集，按返回键关闭卡片。
- 电视遥控器可在章节、选集和字幕时间线面板里上下选择，按返回键先关闭面板，再退出播放器。

## 离线下载

Android 手机、电视和电脑版可以下载电影和剧集，没有网络时也能观看。

- **下载**：在电影或单集的详情页点「下载」，剧集页可「下载本季」。下载服务器上的原文件，同时保存海报和全部文字字幕（SRT、ASS、WebVTT，外挂和内嵌的都保存）。账号没有下载权限时提示「服务器不允许这个账号下载」。
- **下载管理**：「媒体库 → 已下载 → 下载管理」显示进度和速度，可暂停、继续、重试、移到最前和删除，也可全部暂停、全部开始、清除已完成。「设置 → 下载」可选同时下载 1 到 3 个（默认 2 个），查看已用空间或清除全部下载。
- **断点续传**：暂停、断网或退出应用后从断开处继续。断网的下载会自动重试；重新打开应用时，未完成的下载自动继续，手动暂停的保持暂停。Android 下载时显示「正在下载 N 项」通知，让下载在后台继续；从最近任务中划掉应用会停止下载，下次打开时继续。Android 13 及以上首次下载时请求通知权限，拒绝也能下载。
- **离线观看**：「已下载」按剧集分组，没有网络也能播放，同一剧集已下载的分集可以连续播放。离线观看的进度会在应用启动、回到前台或打开下载页及详情页时尝试同步到 Emby。应用留在前台时，每 30 秒重试未同步的进度，以较新的记录为准。
- **存储位置**：Android 使用应用专属的外部存储目录（没有时用应用数据目录），macOS 和 Windows 使用应用数据目录下的 downloads 文件夹。删除下载会同时删除文件。

## 网络存储

在「媒体库」页顶部打开「网络存储」，可直接浏览和播放 NAS、网盘里的视频，不经过 Emby。

- **协议**：WebDAV（Basic 认证，可选 HTTPS）、AList（账号登录或游客访问，经签名下载地址播放）、FTP（被动模式，UTF-8 文件名），Android 手机和电视另支持 SMB 2/3（填写共享名称，可带子目录）。电脑版暂不支持 SMB，可在系统中挂载共享，或在 NAS 上开启 WebDAV、FTP。
- **连接**：保存名称、地址、端口和路径。用户名和密码加密保存在系统安全存储中。可测试连接、置顶、调整顺序和删除。
- **AList 访问密码**：打开设置了访问密码的文件夹时输入密码，密码按连接和文件夹加密保存在系统安全存储中，子文件夹沿用上级的密码，文件夹里的视频照常播放。密码错误或在 AList 上改过时会重新询问。在网络存储的编辑页可「忘记文件夹密码」，修改地址、端口或路径时也会清除。
- **AList 两步验证**：账号开启了两步验证时，测试连接、登录和登录过期重新登录时输入身份验证器里的 6 位验证码。验证码只用于这次登录，不会保存。游客访问不受影响。
- **浏览**：文件夹在前，按自然顺序排列（第 2 集排在第 10 集前），视频显示大小。默认隐藏非视频文件和 NAS 的系统文件夹，可在右上角显示全部。返回键回到上一级文件夹，电视遥控器可完成全部操作。
- **播放**：同一文件夹的视频组成播放列表，支持上一集、下一集和自动连播。与视频同名的 SRT、ASS、SSA、VTT 字幕（如 `第1集.chs.srt`）会自动加载。续播进度按文件记录在本机。文件经本机回环地址转给播放器，FTP 和 SMB 也能拖动进度。

## 媒体库管理（Emby 管理员）

只有在 Emby 上是管理员的账号才会看到这些入口，Maokai 登录后会向服务器确认。

- **扫描和刷新**：在媒体库页右上角点「媒体库管理」，或在首页长按、右键媒体库（电视按遥控器的菜单键），可以「扫描媒体库文件」（查找新增、改动和删除的文件）、「刷新元数据」或「扫描所有媒体库」。合并了多个媒体库的视图只能扫描所有媒体库。
- **刷新元数据**：选「补全缺失」只下载缺少的资料和图片；选「全部替换」会重新下载全部资料，覆盖现有内容（包括手动改过的），可勾选「同时替换图片」，开始前会再确认一次。详情页的「刷新元数据」只刷新这部影片、剧集或单集，剧集会连同各季和单集一起刷新（季页面刷新所属剧集）。
- 这些操作由 Emby 在后台完成，Maokai 提示「已开始…」后就可以离开，稍后重新打开页面查看结果。
- **未刮削条目**：电影、剧集和混合媒体库的「媒体库管理」里有「未刮削条目」。Maokai 分批检查媒体库里的电影和剧集并显示进度，列出没有 TMDb、IMDb 或 TVDb 编号（未匹配）、没有简介或没有海报的条目，可按原因筛选。每个条目可以「自动刮削」（让 Emby 补全缺少的资料和图片），或「手动匹配」：按名称和年份搜索服务器的元数据来源，从带海报、年份和简介的结果中选一个，确认后替换现有资料（可选同时替换图片）。「全部自动刮削」逐个提交列表中的条目并显示进度，可以随时停止，返回键也会先停止它。Emby 处理后 Maokai 会重新读取条目，补全的条目从列表中移除；约 1 分钟仍没有变化的条目会标出「自动刮削未能补全」，可以改用手动匹配。

## 应用锁

在「设置 → 隐私」打开「应用锁」，设置 4 到 6 位数字的 PIN 码（Android 手机也可以改用手势图案，至少连接 4 个点）。之后冷启动 Maokai，或离开应用超过「锁定延时」（立即、30 秒、1 分钟、5 分钟，默认 30 秒）再回来，会先显示锁屏，播放页和其他页面都被遮住，正在播放的影片会暂停。只是切换到其他窗口、下拉通知栏或进入画中画不算离开。

- PIN 码可以用屏幕按键、键盘（数字键输入，Backspace 删除，Enter 确定）或电视遥控器输入；打开「输完 PIN 码自动解锁」后输满即解锁。
- 连续输错 5 次需等待 30 秒，重启应用不会清零。更改或关闭应用锁都要先验证当前的 PIN 码或图案。
- 锁屏显示时，耳机线控、蓝牙设备和电视遥控器的播放键不会让锁屏后的影片继续播放（暂停键照常有效），来电结束后也保持暂停，解锁后需要手动继续。开启应用锁后，桌面小组件也不再显示片名和海报。
- 只保存 PIN 码或图案加盐后的 PBKDF2-HMAC-SHA256 哈希（30000 轮）。macOS 保存在应用沙盒内的私有文件中，其他平台使用系统安全存储。忘记后无法找回，只能清除 Maokai 的应用数据，这会同时退出所有账号。

## 桌面小组件（Android 手机）

在手机桌面添加「Maokai 继续观看」小组件（默认 4×2，可调整大小），显示最近 3 部没看完的影片的海报、剩余时间和进度。首页载入「继续观看」时更新小组件，看完一集回到首页也会刷新；小组件本身不联网，载入失败时保留上次的内容。点影片打开它的详情页，属于另一个已登录账号的影片会先切换账号；点标题打开 Maokai。退出所有账号后小组件清空。开启应用锁后，小组件只显示「Maokai」和「已开启应用锁」，不显示片名、海报和进度（已缓存的海报也会删除），点它打开 Maokai 并照常显示锁屏；关闭应用锁后立即恢复。电视版没有小组件。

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

在主目录下构建 macOS 版后，Spotlight 会把 `build/macos` 里的 `maokai.app` 当作一个应用，「应用程序」列表里会多出一个 Maokai。可以在 `/private/tmp` 下的 worktree 中构建，或在不需要时删除 `build/macos`。

## 构建和发布

用 `python3 tool/release.py bump X.Y.Z` 升级版本：它同时修改 `pubspec.yaml`、`lib/diagnostics.dart`、`lib/emby/api.dart` 和 `windows/packaging/Maokai.iss` 中的版本号，并把构建号加一。构建前会检查这几处是否一致。各构建机使用同一个已提交的发布提交、锁文件和更新地址；`build.json` 会记录源码提交和工作区是否干净。构建脚本需要 Python 3.9 或更新版本。

Android 需要 JDK 17 和 Android SDK。可以用 `ANDROID_HOME` 指定 SDK 路径。macOS 需要 Apple Silicon、Xcode 和 CocoaPods。Windows 需要 x64 Windows、Visual Studio 的 x64 C++ 工具链和 Inno Setup 6。

将已安装的 Flutter SDK 加入 `PATH`，先从 pub.dev 或自有镜像准备锁文件中的 Dart 依赖。发布工具通过本地依赖缓存构建。在对应平台运行以下命令，Windows 使用 `py -3` 代替 `python3`。
Android 发布构建使用 Gradle 离线模式，构建机需提前准备所用的 Gradle 和 Maven 依赖缓存。

```sh
python3 tool/release.py build android --output packages
python3 tool/release.py build macos   --output packages
python3 tool/release.py build windows --output packages
```

Android 生成手机和 TV 各自的 ARM64 和 ARMv7 APK。添加 `--android-x64` 可同时生成 x64 APK。macOS 生成 DMG 和 PKG，Windows 生成 x64 安装包和便携版。若 Inno Setup 安装在自定义位置，可用 `MAOKAI_INNO_SETUP` 指定 `ISCC.exe`。

在 Mac 上可以检查 DMG 中的应用能否启动，检查不会把应用装到「应用程序」：

```sh
python3 tool/release.py check-macos --dmg packages/macos/Maokai-macOS-arm64.dmg
```

它把应用复制到 Spotlight 不收录的临时目录，运行 8 秒（`--seconds` 可改）后退出，再从 LaunchServices 注销并删除这份副本。版本默认取 `pubspec.yaml`，可用 `--expect X.Y.Z+构建号` 指定。检查和已安装的 Maokai 共用应用数据，所以要先退出 Maokai。

### 本地原生依赖

构建机可以复用本地缓存。在新机器上，将对应文件从自有镜像复制到同一目录，再为 `build` 指定 `--native-cache <目录>`，或设置环境变量 `MAOKAI_NATIVE_CACHE`。工具会用已锁定依赖提供的校验值检查 SQLite 和播放器二进制。

- Android 需要 Gradle Wrapper 指定的发行 ZIP、`libsqlite3.arm.android.so`、`libsqlite3.arm64.android.so`，以及构建机运行 Flutter 测试所需的 SQLite 文件，例如 `libsqlite3.x64.linux.so`。mpv 内核还需要 `libmpv-android-video-v1.1.7-default-arm64-v8a.jar`、`libmpv-android-video-v1.1.7-default-armeabi-v7a.jar`、`libmpv-android-video-v1.1.7-default-x86_64.jar` 和 `libmpv-android-video-v1.1.7-default-x86.jar`：即 [libmpv-android-video-build](https://github.com/media-kit/libmpv-android-video-build/releases/tag/v1.1.7) 发布的 `default-<ABI>.jar` 加上版本前缀，Gradle 配置时四个都会检查，工具按锁定的 SHA-256 校验后放到 `build/media_kit_libs_android_video/v1.1.7/`。构建 x64 APK 时还要准备对应的 Flutter 引擎依赖和 `libsqlite3.x64.android.so`。
- macOS 需要 `libsqlite3.arm64.macos.dylib` 和 `libmpv-xcframeworks-v0.6.0-macos-universal.tar.gz`。
- Windows 需要 `sqlite3.x64.windows.dll`、`mpv-dev-x86_64-20230924-git-652a1dd.7z` 和 `ANGLE.7z`。

Android 更新沿用已安装版本的签名。`android/release-certificate.sha256` 记录正式版 APK 的签名证书，构建出的 APK 证书不符时 `build android` 会失败，避免发布无法覆盖安装的版本；确需更换证书时设置 `MAOKAI_ANDROID_NEW_CERTIFICATE=1`。使用分发密钥时，设置 `MAOKAI_ANDROID_KEYSTORE`、`MAOKAI_ANDROID_STORE_PASSWORD`、`MAOKAI_ANDROID_KEY_ALIAS` 和 `MAOKAI_ANDROID_KEY_PASSWORD`。macOS 可先签署 `.app`，再用 `build macos --reuse-build` 生成 DMG 和 PKG。设置 `MAOKAI_MACOS_INSTALLER_IDENTITY` 可签署 PKG，完成公证与装订后再发布。[Apple 打包与分发](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

### 分发安装包

正式版发布到 [GitHub Releases](https://github.com/renjiegod/maokai/releases)，由 `tool/github_release.py` 完成，需要已登录的 `gh`：

```sh
# 发布提交已推送到 main，Android 和 macOS 已在该提交上构建到 packages/
python3 tool/github_release.py windows --ref <发布提交> --output packages  # GitHub Actions 构建并核对 Windows 包
python3 tool/github_release.py draft --packages packages --notes notes.md  # 上传安装包和 SHA256SUMS 到草稿
python3 tool/github_release.py publish vX.Y.Z --wait 30                     # CI 通过后发布，并推送到 maokai-server
```

`draft` 要求三端的版本号、构建号和源码提交一致，且构建时工作区干净、提交已合并到 `main`、版本高于当前正式版；上传后核对 GitHub 记录的 SHA-256。`publish` 等待该提交的 CI 全部通过后转为正式版，再把版本信息推送到 [maokai-server](https://github.com/renjiegod/maokai-server)（服务器访问不了 GitHub）。推送失败可重试 `server-push vX.Y.Z`，管理口令取 `MAOKAI_ADMIN_TOKEN` 或钥匙串 `maokai-server-admin`。

使用自有静态文件服务器时，在构建时指定 `--update-url`，再运行下方的发布命令，将 `--root` 设为 `latest.json` 所在的目录。

```sh
python3 tool/release.py publish --packages packages --root /srv/www/maokai --notes release-notes.md
```

`--notes` 可省略。发布脚本先写入 `releases/<版本>+<构建号>/` 和 `SHA256SUMS`，再原子替换 `latest.json`。同一批文件可重试发布。静态服务器应让 `latest.json` 每次重新验证，版本目录可长时间缓存。发布目录也可以通过文件共享提供手动下载。

## 应用更新

默认先向 [maokai-server](https://github.com/renjiegod/maokai-server) 的 `/v1/updates/latest.json` 查询正式版（国内可访问），服务器不可用时改为检查 `MAOKAI_UPDATE_REPOSITORY=renjiegod/maokai` 的 GitHub Releases。安装包仍从 GitHub 下载。`tool/github_release.py publish` 在发布正式版后会把版本信息推送到服务器。Flutter 构建可通过 `--dart-define=MAOKAI_UPDATE_REPOSITORY=owner/repo` 更换仓库。也可通过 `MAOKAI_UPDATE_URL` 或打包参数 `--update-url` 指定静态服务器的 `latest.json`。静态服务器使用 HTTPS，本机回环测试可用 HTTP。现有用户手动安装一次支持应用内更新的版本，后续即可在应用内更新。

Maokai 会在启动时和运行期间检查正式版，也可在「设置 → 关于 Maokai」手动检查。安装包下载后校验大小和 SHA-256，再打开系统安装程序。macOS 的 PKG 固定安装到 `/Applications/maokai.app`，不会改为更新其他位置的同名应用。Windows 便携版会更新到现有目录并保留便携模式。

## Maokai 账号、同步和遥控

在「设置 → Maokai 账号」用用户名和密码注册或登录。账号由 [maokai-server](https://github.com/renjiegod/maokai-server) 提供，默认地址 `https://123.57.160.164/maokai`，构建时可用 `--dart-define=MAOKAI_SERVER_URL=…` 更换（本机调试可用 `http://127.0.0.1:8791`）。

macOS 版将本机凭据保存在应用沙盒内。升级时，旧版仅存在钥匙串中的凭据需要重新填写。重新登录 Maokai 会恢复已同步的 Emby 账号和线路。若旧版启用了应用锁，请先在旧版关闭，升级后再启用。

- **多端同步**：在已连接 Emby 的设备上更新 Maokai 并同步一次。新设备登录同一 Maokai 账号后，会自动恢复已同步的 Emby 账号和全部连接线路，包括代理设置。Maokai 使用加密的 Emby 登录令牌同步账号。Emby 密码仅在向 Emby 登录时使用。Emby 撤销登录令牌后，需要在一台设备上重新登录 Emby。
- **遥控**：同一账号下在线的设备互相可见。手机在「设置 → 遥控其他设备」（或右下角的遥控按钮）中控制电视和电脑的播放、暂停、进度、上一集和下一集；在影片详情页点「投放」，可让电视或电脑直接播放这部影片，目标设备需已登录同一台 Emby。

## DLNA 投屏

- **投屏到电视**：在影片详情页点「投放」，或在播放页右上角点投屏图标，选择同一局域网内的 DLNA 设备（电视、盒子等）。投屏控制页可暂停、跳转、调音量和切换剧集，进度会同步到 Emby。电视无法播放或没有声音时，打开「兼容模式」，由 Emby 转码为 H.264/AAC。
- **直连与转发**：线路为直连 HTTP 时，电视直接从 Emby 读取视频，地址中带有当前账号的访问令牌。线路使用代理或 HTTPS 时，视频经本机转发给电视，投屏期间需保持 Maokai 运行。
- **接收投屏**：在「设置 → 投屏」打开「接收 DLNA 投屏」，手机上支持 DLNA 的视频 App 即可把视频投到这台设备。电视版默认开启，手机和电脑默认关闭。Maokai 需在前台运行才会显示投来的视频。Windows 首次开启时可能弹出防火墙提示，需允许专用网络访问。

[开源调研和技术方案](docs/emby-client-technical-proposal.md)
