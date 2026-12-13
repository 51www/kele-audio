# kele-audio

**基于 B 站与 Apple Podcasts 的 Flutter 听书 / 播客应用**

把 B 站当作"听书库"：有声小说、评书、相声、讲书、音乐……点开即听；再把苹果播客接进来做第二内容源，热门、商业、人文、科技、英语学习一并可搜可听；一键切换儿童模式，给孩子一个绘本与儿歌的世界。

> 当前版本 **v1.4.6**：规划功能已全部实现，可按下方说明构建 APK 安装使用。

## 简介

kele-audio 是一款**免登录、无广告、专注收听**的第三方听书播放器：

- 🔓 **免登录**：不登录即可浏览、收藏、收听、记录进度；只有想听 192K / Hi-Res 高音质时才需要扫码绑定 B 站账号；
- 📻 **双内容源**：听书取自 B 站公开内容（有声书 / 相声曲艺 / 讲书 / 音乐 / 电台 / 英语听力），播客取自 Apple Podcasts，发现页一键切换；
- 🎧 **专注收听**：章节连播、断点续播精确到秒、0.5x–3.0x 倍速、睡眠定时、后台播放与锁屏控制；
- 📖 **也能读**：本地导入 TXT / EPUB / PDF / MOBI / 网页文章，阅读、朗读、划线、离线查词一条链路；
- 🧒 **儿童模式**：一键切换儿童向界面与白名单内容（绘本 / 儿歌 / 童话 / 睡前故事 / 科普），只换皮与内容，不限制操作；
- 🔒 **数据只在本地**：收藏、进度、统计、设置与本地书全部本机存储，可导出备份文件换机；播放地址只存内存、不落库。

## 功能

### 内容发现

- **双形态**：发现页右上角一个按钮在「听书 / 播客」间切换，两种形态共用同一套双列卡片与搜索入口，搜索占位与结果随形态切换；冷启动默认听书，没切过去就不会为播客付请求与内存；
- **听书分类**：推荐 / 有声书 / 相声曲艺 / 讲书 / 音乐 / 电台 / 英语听力，分类条横滑，下拉刷新、触底分页，来回切分类保留滚动位置与已加载内容；
- **播客频道**：热门 / 商业财经 / 故事人文 / 科技 / 英语学习。热门取 Apple 榜单，其余按频道关键词检索；榜单超时或 504 时自动回退旧版 RSS 榜单，两条都失败给可重试空态而不是静默留白；
- **搜索**：听书搜专辑、播客搜节目与主播（中英双区合并），本地历史最近 10 条可单删/清空，请求节流防风控；
- **专辑详情**：听书为章节目录（懒加载、正序/倒序、逐章「未听 / 在听 x% / 已听完」）+ 播放全部 + 单集点播 + 收藏 + 缓存整本；播客为单集列表（默认最新在上）+ 更新频率 + 进页提示「更新 N 集」，不做整本缓存；
- **断网兜底**：分类首页与榜单本地缓存，断网或接口异常时仍可浏览缓存内容并给出提示。

### 播放

- **版式**：去掉了顶部标题栏，只留收起与「第 x / y 章」；封面居中放大（随屏宽 140–300 伸缩），下方是专辑与章节标题、右侧目录入口；进度条与播放/上下一章收进同一块玻璃面板，收藏 / 定时 / 倍速 / 文稿 / 缓存 / 更多沉到屏幕最底；
- **封面扉页**：封面缺失或加载失败时，用暖米白纸底 + 耳机线描的占位扉页顶上，卡片与书架改同色纸底加书名首字，不再露主题色块；
- **引言卡**：封面下方一句短句，优先用你自己的划线（标注《书名》· 章节，可点进「我的划线」），没有划线时用内置语料每天轮换；
- **播放控制**：播放/暂停、上一章/下一章、进度条拖拽 seek 精确到秒、目录抽屉点章起播；
- **倍速**：0.5x–3.0x，0.25 一档，常用 0.75 / 1 / 1.25 / 1.5 / 2.0 单独给按钮；
- **睡眠定时**：5 / 10 / 15 / 30 / 60 分钟预设 + 自定义 1–180 分钟（手输数字，展开即聚焦全选，越界红框提示并置灰）/ 本章结束；倒计时徽标实时显示，超 1 小时改 h:mm:ss，避免 `89:56` 读错；
- **播放模式**：顺序播放 / 列表循环 / 单曲循环（页内不切，由设置页「默认播放模式」决定）；
- **文稿**：仅听书形态提供，播放页「文稿」切到「固定标题 + 可滚动文稿」视图，内容来自 B 站人工 / AI 字幕，只走内存缓存不落库，无字幕显示「本章暂无文稿」；播客没有文稿也不做缓存，两个入口直接不出现；
- **后台与锁屏**：后台播放、锁屏与通知栏控制、线控/蓝牙耳机按键；音频焦点处理（来电打断自动暂停、挂断恢复、拔耳机暂停）；
- **断点续播**：播放中定时落盘，冷启动回到上次的专辑、章节与秒级进度，跨章续播；
- **地址自愈**：播放地址过期（403 / 超时）自动重新取址并 seek 回原位，不打断收听；
- **MiniPlayer**：全局迷你播放条（封面进度环、播放/暂停、关闭），换页不丢。

### 书架

- **三列网格**：收藏的专辑与导入的本地书放在同一张网格里，靠封面角标区分来源（本地书显示格式，播客专辑角标在左上）；
- **继续收听**：顶部一行直接续播最近一条记录，听书显示「继续收听《书名》· 第 N 集」，本地书显示「继续阅读」；
- **排序与删除**：最近 / 收藏时间 / 标题三套口径；长按进多选删除（含全选），删本地书会一并清理本地文件；空态引导跳发现页。

### 本地书与阅读

- **导入**：支持 TXT（自动识别 UTF-8 / GBK 编码并切章）、EPUB、PDF（文字层）、MOBI / AZW（无 DRM），以及公众号/网页文章链接（导入时抓取正文保存快照，离线可读，支持重新抓取）；
- **书架归位**：本地书不再单独分区，和收藏专辑一起进三列网格，靠封面角标标出格式（TXT / EPUB / PDF / MOBI）与已读百分比；
- **阅读页**：分页与滚动两种阅读方式，字号/行距/边距/字重可调，配色跟随当前主题（暖纸 / 薄荷 / 墨灰）与儿童模式；章节目录（正序/倒序、点章跳转）、阅读进度保存与断点续读；
- **听书**：三档引擎——系统朗读（离线）、Edge 在线朗读（免密钥）、MiMo 在线朗读（API Key，内置 9 种中英文音色并可探测账号下全部音色）；设置页或听书播放页都能切引擎与音色、调语速与音调；朗读时段落高亮并自动跟随滚动，支持上一段/下一段、睡眠定时、断点续听，退出阅读页或锁屏后仍可继续，通知栏与锁屏可控制；
- **活动记录**：静读与听书时长分别计入「听书统计 → 阅读时长」，并出现在最近记录里；
- **划线**：阅读时划选原文即可添加下划线（四色可选），阅读页可看本书划线，「我的 → 我的划线」按书汇总全部划线文本并支持导出纯文本；播放页引言卡优先取用这些划线；
- **离线查词**：选中英文单词或短语可查释义，词库按需下载、查询全程离线；提供精简（约 3.9MB / 2.7 万词条）与完整（约 66MB / 77 万词条）两种词库可选；整句只给逐词释义，不做整句翻译。

### 离线缓存

- **缓存能力**：整本缓存 + 单章缓存（串行下载队列），暂停 / 继续、单集删除、整本删除、全部清理；
- **离线播放**：断网可播已缓存内容（Android 本地文件 / Web 端 blob）；播放时优先命中本地缓存；「仅播放已缓存」门禁开关；
- **管理页**：总占用与任务列表、下载状态与进度、按专辑分组管理。

### 听书统计

- 「我的」页三张卡：今日 / 本周 / 累计收听时长；
- 统计页把**收听趋势**放在最上面（周 / 月切换，纯 Flutter 画的渐变柱状图，不引图表库）；
- 其下是阅读时长（本周 / 累计，静读与听书分开计）与累计听完张数；
- 最近记录可单条点开、可一次清空；
- 数据由本地播放日志聚合，**不上传**。

### 我的

- 顶部三张卡：今日 / 本周 / 累计收听时长；下面 5 个入口——离线缓存、我的划线、离线词库、听书统计、设置；
- 独立的「关于」页已并入「设置 → 版本与更新」，少了层跳转。

### 儿童模式

- 一键开关（关闭走二次确认防误触）：儿童向界面主题 + 白名单内容过滤（绘本 / 儿歌 / 童话 / 睡前故事 / 科普）；
- 白名单过滤：正向特征词 + 成人向否决词 + 时长门槛，配置支持远端覆盖，附人工终审流程；
- 仅切换主题与内容，**不做**操作限制；书架、播放与发现的操作方式与平时完全一致。

### 外观与设置

- **主题**：三套皮肤——暖纸书卷（浅）、薄荷春芽（浅绿）、静夜墨灰（深色），点一下即时换肤、重启保留；进儿童模式自动套用儿童皮肤，退出恢复原主题；
- **播放偏好**：默认音质 64K / 132K / 192K（需绑定 B 站）/ Hi-Res（需大会员），切换立即生效并自动续播；默认播放模式三选一；
- **高级设置**：编辑精选显隐、发现页类型显隐（「推荐」固定显示）；
- **其余分区**：儿童模式、账号绑定、本地书 · 听书、数据备份、版本与更新各自成块，设置页一屏到底不必再翻子页。

### 账号与备份

- **B 站账号**（可选）：App 扫码绑定，解锁高音质音源；登录态仅存本机，可随时解绑，收藏与收听记录不受影响；
- **数据备份 / 还原**（可选）：在设置页把设置、书架、历史与进度、收听统计打包成本地备份文件导出（可选密码加密），换机 / 重装后从备份文件一键还原；还原前逐项确认覆盖范围，云同步数据不参与迁移。

### 数据与隐私

- 收藏、历史、进度、统计、设置、本地书与阅读记录**全部本地存储**，无需注册，不上传服务器；
- 播放地址只存内存、不落库；备份与划线导出文件由用户自行保存与传递；
- 本地书朗读：选择「系统朗读」时不联网；选择「Edge 在线朗读」时，待朗读的正文会发送至对应朗读服务方，请按需选择；
- 离线词库：词库包需联网下载（仅访问内置发布源），查词与划线均完全离线，选中的阅读内容不会上传。

### 检查更新

- **入口在「设置 → 版本与更新」**（独立的「关于」页已并入设置）：只显示当前版本与升级入口，手动触发检查；
- Android 走「检查 → 下载 → 安装」完整闭环，**永不强制**，任意阶段可取消/关闭；Web 只保留仓库链接；
- **国内镜像加速**：下载自动走镜像、失败回退官方直连；支持 `--dart-define=UPDATE_MIRROR=https://你的镜像/`（逗号分隔，排最前）追加自有镜像，镜像失效无需发版；
- **安全校验**：下载完成后按 GitHub asset 的 `sha256:` digest 校验文件哈希，不匹配自动换源重下，防第三方镜像投毒；digest 缺失则跳过校验不阻断。

## 待完成功能项

- [x] **客户端检查更新**：设置 → 版本与更新 手动检查 GitHub Releases，Android 支持下载安装闭环（详见 `docs/release-notes.md` v1.2.0）；
- [x] **阅读及朗读本地书籍**：导入 TXT / EPUB / PDF / MOBI / 网页文章，支持阅读与系统/Edge 朗读收听（详见 `docs/release-notes.md` v1.4.0）；
- [ ] **音频文档同步**：播放音频时与原稿同步高亮

以下截图取自应用实际运行画面（暖纸书卷主题，v1.4.6）：

| | | |
|:---:|:---:|:---:|
| <img src="docs/shortscreen/v146-discover-audio.png" width="230" alt="发现页·听书"/> | <img src="docs/shortscreen/v146-discover-podcast.png" width="230" alt="发现页·播客"/> | <img src="docs/shortscreen/v146-player.png" width="230" alt="播放页"/> |
| **发现·听书**：按类型浏览有声书、相声曲艺、讲书、音乐等内容 | **发现·播客**：同一套骨架切到苹果播客，五频道 × 中英双区榜单与搜索 | **播放**：封面扉页、每日引言卡、进度与传输同处一块玻璃面板，睡眠定时与倍速沉底 |
| <img src="docs/shortscreen/v146-shelf.png" width="230" alt="书架页"/> | <img src="docs/shortscreen/v146-stats.png" width="230" alt="听书统计页"/> | <img src="docs/shortscreen/v146-settings.png" width="230" alt="设置页"/> |
| **书架**：在听与收藏列表，自动记录最近收听进度 | **听书统计**：收听趋势置顶，周/月切换，阅读时长与听完专辑分离统计（数据只存本机） | **设置**：儿童模式一键开关、三套主题外观（暖纸 / 薄荷 / 墨灰）、音质与播放模式 |

## 技术

- **Flutter**（仅 Android，API 26+）
- 内容源：B 站公开 Web 接口（WBI 签名、DASH 音频流）+ Apple Podcasts 公开目录（榜单 `rss.applemarketingtools.com`，搜索与详情 `itunes.apple.com`），**不自建后端**；Web 端榜单与搜索走本地反代同源转发，避开 CORS
- 播放内核：`media_kit` + `audio_service`
- 离线词库：可在「我的 → 离线词库」选择精简（约 3.9MB / 2.7 万词条，国内 CDN 多镜像回退）或完整（约 66MB / 77 万词条，ECDICT 全量 CSV）词库；下载源固定内置，可选 `DICTIONARY_SHA256` dart-define 校验精简词库

## 运行方式

环境要求：Flutter 3.38.x（Dart 3.13.5+）、JDK 17、Android SDK。

```bash
# 安装依赖
flutter pub get

# 连接 Android 设备/模拟器后运行
flutter run

# 以 Web（Chrome）方式运行，便于快速调试预览
flutter run -d chrome

# 构建 release APK
flutter build apk --release
```

> 注：项目平台范围仅 Android（API 26+），Web/Chrome 仅用于调试预览。

### Web 预览（浏览器调试）

浏览器有 CORS 限制且禁止设置 UA/Referer 等「禁止头」，无法直连 B 站接口，必须走本地反代 `tool/dev_proxy.mjs`（静态托管 `build/web` + 反代 `/api/*`、`/audio`、`/img`）。

**启动步骤：**

1. 启动反代（首次需要，之后可保持常驻）：

   ```powershell
   node tool/dev_proxy.mjs          # 默认 http://localhost:8088
   ```

   想换端口：`$env:PORT=9000; node tool/dev_proxy.mjs`

   判断是否已在运行：访问 `http://localhost:8088/__health`，返回 `ok` 即已启动，跳过此步。

2. 改过 `lib/` 代码后重新构建（反代无需重启，它按请求实时读 `build/web`）：

   ```powershell
   flutter build web --release
   ```

3. 浏览器访问 **http://localhost:8088**。

## 本地单平台打包（需对应平台工具链）：
```bash
# Android：分 ABI 打包（推荐，单个包更小）；CI 已不再产出 universal 胖包
flutter build apk --release --split-per-abi
# 按 pubspec 版本号重命名产物（跨平台通用：Windows / macOS / Linux，需装 Flutter）
# 执行后：app-arm64-v8a-release.apk -> kele-music-<版本>-android-arm64-v8a.apk
dart tool/rename_release_apk.dart

# Android AAB（上架 Play；--split-debug-info 分离符号便于崩溃上报）
flutter build appbundle --release --split-debug-info=build/symbols
dart tool/rename_release_apk.dart
# 执行后：app-release.aab -> kele-music-<版本>-android.aab

# 如需本地装机的 universal 包（含全部 ABI，体积较大）：
flutter build apk --release
flutter build windows --release        # Windows（需 VS C++ 桌面开发）
flutter build macos --release          # macOS（需在 Mac 上）
flutter build linux --release          # Linux（需 GTK3 dev）
flutter build ios --release --no-codesign   # iOS（需在 Mac 上）
# Web 必须带 canvaskit 自托管参数，否则会去访问被墙的 gstatic
flutter build web --release --dart-define=FLUTTER_WEB_CANVASKIT_URL=/canvaskit/
# 默认：免签名 release 构建 + 手动打成「未签名 IPA」
./build_ipa.sh
# 产物：build/ios/ipa/Runner.ipa（未签名，需自行重签才能装设备）

# 正式分发：Ad Hoc 签名（需先在 Xcode 给 Runner 配好 Team + Ad Hoc 描述文件）
./build_ipa.sh --signed
# 产物：build/ios/ipa/Runner.ipa（已签名，可装到已注册设备）
```
**常见问题：**

| 现象 | 原因 | 解决 |
|---|---|---|
| 「加载失败 / WBI 密钥获取失败」 | 用 `flutter run -d chrome` 启动，页面跑在 Flutter 自带端口，绕过了反代 | 改走 `http://localhost:8088`（见上方启动步骤） |
| 接口 502 / 请求失败 | 网络问题，反代转发不到 B 站 | 查看 dev_proxy 终端的 `[api] FAIL` 日志，检查本机网络 |
| 页面仍是旧内容 | `build/web` 未重新构建 | `flutter build web --release` 后刷新浏览器 |

日常预览不要用 `flutter run -d chrome`；`flutter run -d windows` 调试原生逻辑可以（原生端直连，不走反代）。

 

## 免责声明

本应用为第三方个人开发的播放工具，与哔哩哔哩官方无任何关联或背书。应用内所有音频、封面、文字等内容均来自第三方平台的公开链接，版权归原作者及相关权利人所有。本应用不存储、不修改、不二次分发任何内容，仅供个人学习与收听使用。

## 开源协议

MIT 开源协议。

## 致谢

本项目引用与依赖了以下第三方项目，谨致谢意：

### 参考项目

| 项目 | 用途 |
|---|---|
| [abts（阿B听书）](https://github.com/fengqiao57/abts)（MIT 协议） | 技术选型与核心逻辑参考：`media_kit` 取流播放、WBI 签名与风控节流、断点续播、离线缓存等实现对照 |
| [anx-reader（安读）](https://github.com/Anxcye/anx-reader)（MIT 协议） | 本地书阅读集成方式参考：Flutter + WebView + foliate-js 的容器与交互设计 |
| [ECDICT](https://github.com/skywind3000/ECDICT)（MIT 协议） | 离线英汉词库数据源；仅按用户选择下载，不随包内置 |
| [bilibili-API-collect](https://github.com/SocialSisterYi/bilibili-API-collect) | B 站 Web 接口社区逆向文档，WBI 签名算法与 DASH 音频流接口的对接依据 |

### 本地集成（vendored）

| 项目 | 许可证 | 用途 |
|---|---|---|
| [foliate-js](https://github.com/johnfactotum/foliate-js) | MIT | EPUB 渲染内核（分页/滚动、目录、CFI 定位），位于 `assets/reader/foliate-js/` |
| [Readability.js](https://github.com/mozilla/readability) | Apache-2.0 | 网页文章正文提取，位于 `assets/reader/readability/` |

### 开源依赖

| 项目 | 用途 |
|---|---|
| [Flutter](https://flutter.dev) | 应用开发框架（Android 目标） |
| [media_kit](https://pub.dev/packages/media_kit) + [media_kit_libs_audio](https://pub.dev/packages/media_kit_libs_audio) | 播放内核（libmpv），支持带 UA/Referer 的 HTTP 取流 |
| [audio_service](https://pub.dev/packages/audio_service) | 后台播放、锁屏/通知栏媒体控制 |
| [dio](https://pub.dev/packages/dio) | HTTP 客户端（B 站接口请求） |
| [provider](https://pub.dev/packages/provider) | 状态管理 |
| [go_router](https://pub.dev/packages/go_router) | 路由导航 |
| [shared_preferences](https://pub.dev/packages/shared_preferences) | 本地键值存储（收藏/进度/设置等 JSON 数据） |
| [crypto](https://pub.dev/packages/crypto) | WBI 签名哈希计算 |
| [cached_network_image](https://pub.dev/packages/cached_network_image) | 封面图加载与内存/磁盘缓存 |
| [flutter_cache_manager](https://pub.dev/packages/flutter_cache_manager) | 图片磁盘缓存管理（设置页清除缓存） |
| [path_provider](https://pub.dev/packages/path_provider) | 离线缓存音频文件目录 |
| [web](https://pub.dev/packages/web) | Web 端 IndexedDB 访问（离线缓存） |
| [qr_flutter](https://pub.dev/packages/qr_flutter) | 扫码登录二维码渲染 |
| [flutter_inappwebview](https://pub.dev/packages/flutter_inappwebview) | 阅读页 WebView 容器与网页正文抓取 |
| [edge_tts](https://pub.dev/packages/edge_tts)（MIT） | Edge 在线朗读合成（免密钥） |
| [flutter_tts](https://pub.dev/packages/flutter_tts) | 系统朗读引擎 |
| [archive](https://pub.dev/packages/archive) | EPUB 打包（TXT / PDF / MOBI / 网页正文转章节） |
| [charset](https://pub.dev/packages/charset) | TXT 编码识别与 GBK 解码 |
| [cupertino_icons](https://pub.dev/packages/cupertino_icons) | iOS 风格图标 |
| [flutter_lints](https://pub.dev/packages/flutter_lints) | 静态检查规则（开发期） |
