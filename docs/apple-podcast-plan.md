# 苹果播客接入方案（M11 预研）

> 目标：在现有听书 App 内新增「苹果播客」内容源，让用户能搜到、订阅、播放 Apple Podcasts 里的节目，
> 与现有书架/续播/倍速/睡眠定时/离线缓存保持一致体验。
>
> 边界：不引入后端、不做账号体系、不转存音频、不二次分发。仅在线播放出版方 RSS 直链。
> 本文只做设计，不含代码。落地前需先过文末「待拍板决策」。

---

## 0. 现状（已实测）

| 项 | 结果 |
|---|---|
| 运行环境 | Flutter 3.47.9（`/Users/apple/development/flutter/bin` 需手动加 PATH），项目声明 3.38.x，实际构建通过 |
| 运行方式 | `flutter build web --release --dart-define=FLUTTER_WEB_CANVASKIT_URL=/canvaskit/` + `node tool/dev_proxy.mjs` → `http://localhost:8088` |
| 实际状态 | 发现页正常渲染并拉通 B 站真实数据（走 `/api/*` 反代），书架/我的可进 |
| 内容结构 | `assets/api/content_config.json` 驱动：分类 → 查询（`QuerySource.search/series/up`）→ `DiscoverSource` 拉 B 站 |
| 现有「播客」分类 | 存在（`id: boke`），但内容是 B 站上搬运的播客视频，**不是真播客源** |
| 数据模型 | `Album`（bvid / upMid / sourceType=multiPart\|series）+ `Chapter`（bvid / cid / durationSec） |
| 取址链路 | `_openChapter` → `albumSource.resolveCid` → `PlayUrlService.resolve(bvid, cid)` → `engine.open(url, headers)`；地址只存内存 90 分钟，绝不落库 |

**结论：接入苹果播客不是「加个接口」，而是给现有单一数据源加一个「第二内容源」，并把取址这一步从 bili 专用改成可插拔。** 改动面可以控制在 4~5 个文件。

---

## 1. 三层数据来源（对应三种需求）

| 层 | 数据源 | 提供什么 | 用在 |
|---|---|---|---|
| L1 目录 | iTunes Search / Lookup API（免费无 key） | 搜索节目、节目元数据、最近 200 集、单集音频直链 `episodeUrl` | 发现页、搜索、详情页、播放 |
| L2 全量 | 节目 RSS（`feedUrl`） | 超过 200 集的历史单集、`pubDate`、`enclosure` | 「全部单集」「更新的集」 |
| L3 播放 | `episodeUrl`（出版方 CDN） | 可直接交给 media_kit 的 mp3/m4a | 播放与离线缓存 |

三层按需启用：**首版只做 L1 + L3**，200 集对绝大多数节目够用；L2 留到「用户抱怨老节目听不到」时再补，避免一上来就写 RSS 解析器。

已验证的接口事实（北京实测）：

- `lookup?id={showId}&entity=podcastEpisode&limit=200` 返回**节目自身一条 + 单集若干条**，必须按 `wrapperType == podcastEpisode` 过滤，否则第一条没有 `episodeUrl`。
- `episodeUrl` 是一串 302（实测 The Daily 走 podtrac → pfx.vpixl → swap.fm → simplecast，5 跳），必须允许重定向。
- 支持 Range 请求，返回 `206`，拖动进度条正常。
- `limit` 上限 200，改多大都无效。
- `country` 必须显式传，不传默认美国区。

---

## 2. 模型改造（最小侵入）

不在 `Album` 里堆播客字段，只加一个来源标记，其余靠语义复用：

| 现有字段 | 苹果播客侧含义 |
|---|---|
| `Album.id` | `apple:show:{collectionId}`（命名空间前缀，避免与 bvid/season id 冲突） |
| `Album.source`（**新增**，默认 `bili`） | `bili` / `apple` |
| `Album.title` | `collectionName` |
| `Album.coverUrl` | `artworkUrl600`（把 `100x100` 段替换为 `600x600`） |
| `Album.upName` | `artistName`（主播/出品方） |
| `Album.intro` | `description` 截断（建议 300 字，列表页只用前 2 行） |
| `Album.chapterCount` | `trackCount`（与「最近 200 集」区分：接口只回 200） |
| `Chapter.id` | `apple:ep:{trackId}` |
| `Chapter.cid` | **存 `trackId`**（复用现有 int 字段，语义从「B 站 cid」放宽为「源侧章节 id」） |
| `Chapter.durationSec` | `trackTimeMillis / 1000`（缺失时按 0 处理，进详情页再补） |
| `Chapter.index` | 按 `releaseDate` 倒序后的序号 |

`Album.fromJson` 对缺 `source` 的历史数据默认 `bili`，旧书架/历史记录/进度全部不用迁移，这是选这套方案的主要原因。

---

## 3. 取址改造：把 bili 专用逻辑变成可插拔

现状 `_openChapter` 里硬编码了「`cid == 0` 就 `resolveCid`」「`bvid` 为空就报错」，这是唯一的硬耦合点。

引入一个解析器接口，两种实现：

- **BiliResolver**：内部仍是 `resolveCid` + `PlayUrlService.resolve` + `headersFor`，行为零变化（回归风险最低）。
- **AppleResolver**：直接用 `cid`(=trackId) 向 lookup 取 `episodeUrl`，产出候选列表：
  1. 原始 `episodeUrl`（含跳转链）
  2. 去掉 tracking 前缀的直链（`dts.podtrac.com/redirect.mp3/` 之后的部分）
  3. `http` 版本（仅在 Android 已配 cleartext 时启用，默认不开）

解析器返回统一结构：`{url, headers, 预期有效期}`。bili 侧 `headers` 是 UA+Referer，`expires` 90 分钟；apple 侧 `headers` 为空，`expires` 为空（但内存缓存仍建议 10 分钟，避免反复 lookup）。

`_openChapter`、`_recover`、`debugExpireCurrentUrl` 三处统一改走解析器。改完 B 站链路必须回归全绿，这是 M11.1 的准出条件。

> 注意：播客地址**不落库**这条硬约束继续成立——`Chapter` 只存 `trackId`，每次播放时取址，与现有 R5 设计同构。

---

## 4. 发现与搜索

### 4.1 发现页：复用配置驱动

`content_config.json` 的 `queries` 增加一种来源：

```
{ "source": "apple", "keyword": "科技", "country": "cn", "limit": 20 }
```

`DiscoverSource.fetchPage` 增加分支：apple 查询 → Search API → 组装 `Album(source: apple)`。这样**发现页 UI 一行不用改**，还能吃到现有的远端配置热修复能力（AGENT.md R1）。

播客分类建议改成混合源：apple 优先 + bili 兜底。中文区目录较小，纯 apple 可能撑不满一页；纯 bili 又都是搬运内容。

### 4.2 搜索页

现有 `searchAlbums` 只搜 B 站。建议在结果页做分区：「苹果播客」区块 + 「B 站」区块，各自带来源角标。用户能一眼看出这条内容是直连出版方的还是站内搬运。

### 4.3 兜底入口

加「粘贴 Apple 播客链接 / ID」入口：解析出 `collectionId`（链接里 `id` 后面的数字）后直接进详情页。这个入口解决两件事：中文搜索覆盖不全、以及用户从 Apple Podcasts 里找到节目想搬过来听。

---

## 5. 缓存与存储

| 数据 | 位置 | 有效期 | 理由 |
|---|---|---|---|
| 节目元数据 | `shared_preferences`，key `apple:show:{id}` | 7 天 | 标题/封面/简介几乎不变 |
| 单集列表 | 同一 JSON 内 | 6 小时 | 新集频率以天计，6 小时足够 |
| 单集音频地址 | **仅内存** | 10 分钟 | 遵守「地址不落库」；CDN 签名会失效 |
| 离线音频 | 复用 `offline_audio_store` | — | 按 `chapter.id` 落盘，天然隔离 |

不使用 SQLite，与现有「shared_preferences + JSON」的存储口径保持一致。

**一个待实测点**：离线存储现在把文件统一写成 `.m4s`（`offline_audio_store_io.dart`），播客多为 `.mp3`。libmpv 一般按内容嗅探，但 Android 上需要实测能否正常播放与 seek；若不稳，方案是按响应 `Content-Type` 决定后缀，或给 key 带上扩展名。

---

## 6. 网络、容错与合规

**网络**：Android 端直连 `itunes.apple.com`，实测 TTFB 130~147ms，国内有 ISP 边缘，不需要反代（反代只服务 Web 预览的 CORS 限制）。

**音频才是真瓶颈**：同一轮测试里 simplecast 跑到 1.44MB/s，blubrry 45 秒 0 字节直接超时。因此播放侧必须有三件事：

1. **预检**：进播放页先发 1 字节 Range，3 秒不返回就判定不可达，直接提示，不让用户看转圈。
2. **降级**：候选地址按顺序试，全挂给明确文案「该节目当前网络不可达」，而不是笼统的「播放失败」。
3. **不中转**：服务端中转能解决速度，但等于替出版方分发音频，版权与带宽都不划算，明确不做。

**合规**：

- 只在线播放 + 用户本机离线缓存，不提供导出/分享音频。
- 封面与简介来自 Apple 目录，条款上属「商店推广素材」；长期使用建议优先取 RSS 里的 `itunes:image`，Apple 图仅作兜底。
- 「关于」页免责声明补一条：播客内容版权归各自出版方。

---

## 7. 里程碑拆分

| 阶段 | 内容 | 准出条件 |
|---|---|---|
| **M11.0 数据源验证** ✅ | 12 关键词 × cn/us 搜索 + 13 档节目 × 3 集探测 | 已完成，见 `docs/apple-podcast-probe.md`：中文 39/39 可播、TTFB p50 615ms、200 集上限坐实、英文境外源基本不可用 |
| **M11.1 取址抽象** ✅ | `PlaySource` 接口 + `BiliPlaySource` + `PlaySourceRouter`；播放核心三处取址统一 | 已达成：`flutter test` 29/29 通过，B 站行为零变化 |
| **M11.2 苹果源接入** ✅ | `PodcastSource`（榜单/搜索/lookup）、`ApplePlaySource`、`Album.source/region`、发现页切换、详情页播客形态、书架角标 | 已达成：榜单/搜索/单集/播放/收藏全链路实测通过 |
| **M11.3 搜索与兜底** | 搜索页双分区、粘贴链接入口、书架收藏 | 收藏后能在书架看到并续播 |
| **M11.4 体验与容错** | 预检、候选降级、错误文案、仅 Wi-Fi 播放开关、离线缓存适配 mp3 | 弱网下不出现无限转圈；飞行模式有明确提示 |

M11.1 是关键路径，必须先做完再动 apple，否则 B 站链路会被连带破坏。

---

## 8. 风险清单

| 编号 | 风险 | 应对 |
|---|---|---|
| R1 | 单节目最多 200 集，老节目听不到 | **已成为 P1**：13 档样本里 12 档超过 200 集，详情页需明示「仅最近 200 集」，L2 补历史提前 |
| R2 | 境外托管不稳定（实测 blubrry/omny 超时、simplecast 5.5s） | **按托管商而非语言判断**：中文节目与国内出品的英语节目都走 xmcdn/荔枝/megaphone（英语专项 20/20 可播）；blubrry/omny/nyt simplecast 按失败兜底。英语学习照接苹果源 |
| R3 | 中文节目在 `country=cn` 覆盖不足 | 双区查询（cn + us）合并去重；关键词中英都发 |
| R4 | 现有「播客」分类是 B 站搬运，接入后两套内容混淆 | 见待拍板决策 1 |
| R5 | 离线文件扩展名 `.m4s` 对 mp3 的影响 | M11.0 阶段实测，必要时按 Content-Type 定后缀 |
| R6 | 儿童模式内容不可控 | apple 源不进入 children 分类，白名单机制不变 |

---

## 9. 待拍板决策

1. **播客分类：替换还是并列？** 建议「apple 优先 + bili 兜底」混排在同一个「播客」分类，用来源角标区分；而不是新开一个分类（分类越多，发现页越乱）。
2. **要不要「订阅」这个概念？** 苹果播客的心智是订阅 + 追更，现在的书架是「收藏」。建议首版复用书架，把书架卡片文案在 apple 源下显示「已订阅 N 集」；单独做订阅体系留到有「新集提醒」需求时。
3. **是否允许粘贴 Apple 链接作为兜底？** 建议允许，成本极低，能兜住中文搜索覆盖不全的问题。

---

## 10. 下一步

决策 1~3 定下来后，按 M11.0 → M11.1 推进：先出数据源可用率报告，再动取址抽象。两者都不需要改 UI，风险可控。
---

## 11. 界面落位（已与产品确认）

> 本节为最终口径，与第 4 节冲突处以本节为准。

### 11.1 发现页

- **删除「编辑精选」区块**。现有实现由 `settings.featuredVisible` + 配置 `featured` 控制，置空配置或关掉开关即可，无布局改动。
- 首屏结构变为：搜索框 → 品类 chips → 内容列表。省下的纵向空间不补内容，让列表更早露出。
- **顶部不放任何「听书 / 播客」文字标签**。切换入口是**搜索框右侧的独立圆角图标按钮**（不内嵌在输入框里），宽度约 40，与搜索框同高、同圆角，间距 8~12；搜索框相应缩短，不换行、不挤压。
- 点击该按钮**整页切换**：placeholder 与搜索数据源、品类/分类行、内容列表、分页与刷新全部跟随；冷启动默认听书，会话内记住选择。
- 两种模式各自保留状态（选中项、滚动位置），切换不得触发重新请求；实现上用 `IndexedStack` 保持两棵子树存活。
- 按钮同时承担**状态指示**：听书态显示耳机图标、低对比度（次级色）；播客态显示话筒图标并填充主题色浅底。默认态安静，非默认态明确，避免用户不知道自己处在哪个模式。
- 图标语义固定：听书=耳机，播客=话筒；不使用漏斗/齿轮/列表等易被误读为筛选或设置的图形。触控区不小于 44×44。

### 11.2 书架（不做 tab，靠角标区分）

书架维持现状：本地书与收藏专辑共用一套 `_ShelfEntry` 合并列表、三列网格、三种排序口径，**不新增页面级 tab，也不加播客专属排序/筛选**。

- 播客条目靠封面角标辨识，复用现有 `_CoverBadge`（已有 `.text` / `.icon` 两个构造，无需新组件）。
- 角标位置：封面**左上角**（右下已被集数与主播名占用；左上平时空置，仅多选态被 `_SelectDot` 占用，此时隐藏播客角标，选择态优先）。
- 两种状态：
  - 无新集 → 话筒图标（12px）
  - 有新集 → 话筒图标右侧叠数字圆点，显示未听新集数，超过 9 显示 `9+`
- 发现页的播客卡片复用同一角标，保持视觉语言一致。
- 排序沿用「最近 / 收藏时间 / 标题」，播客随最近播放自然靠前；**不实现「有更新优先」排序**（没有 tab 承载它，也不值得为它新增筛选入口）。

### 11.3 数据模型补充（新集判定）

角标上的数字**不能**用播放进度算。必须在订阅记录上新增 `lastCheckedAt`（进入详情页时刷新），新集 = `releaseDate > lastCheckedAt` 的单集数；否则用户没点开的老单集会永远算作「新」，几周后数字只增不减，标记彻底失效。

### 11.4 其余页面

- 详情页：复用现有专辑页，播客侧增加简介、更新频率、单集倒序；>200 集给「全部单集」入口（L2 RSS）。
- 播放页：播客没有音质档位、没有字幕、也不做离线缓存 → 隐藏「文稿」「缓存」入口（只留收藏 / 定时 / 更多）；shownotes 折叠展开留到 M11.3。
- 我的：新增「播客」设置组（粘贴 Apple 链接、仅 Wi-Fi 播放、清空播客缓存）。
- 儿童模式：播客侧整体隐藏。
- 听书频道原「播客」chip 改名「电台」并保留（B 站搬运的访谈/电台内容，不丢），与播客频道区分。
