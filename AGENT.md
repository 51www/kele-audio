# AGENT.md — 开发阶段指引

> 本文件是 AI/开发代理在本仓库工作时的上下文入口。开始任何开发任务前，先读本文件，再按需读 `docs/` 下的对应文档。

## 项目概述

**kele-audio**：一款基于 B 站内容的 Flutter 安卓有声听书应用。不自建后端，通过 B 站公开 Web 接口取数。核心功能：发现页按类型浏览（有声书/相声曲艺/讲书/音乐/播客/英语听力）、书架收藏、完整播放链路（后台/锁屏/断点续播/倍速/睡眠定时）、儿童模式（儿童向 UI 主题 + 白名单内容过滤）。

产品定位：**个人/小范围使用工具**，非公开发行产品。

## 文档索引（按需阅读）

| 文档 | 内容 | 何时读 |
|---|---|---|
| `docs/theme.md` | 六套 UI 主题的风格提示词与调色参考（含儿童模式选型） | 涉及任何 UI/主题工作时读 |
| `docs/shortscreen/` | 风格参考截图（theme.md 的源图） | 需要视觉参考时 |
| `docs/reader-plan.md` | M9 阅读与听书：调研结论、选型决策（D1~D8）、总体架构、依赖与许可证 | 做 M9 任何工作前先读 |
| `docs/reader-design.md` | M9 技术设计：目录结构、数据模型、导入管线、WebView 桥协议、TTS 引擎 | 实现 M9 各阶段时对照读 |
| `docs/reader-milestones.md` | M9 里程碑：M9.0~M9.4 任务分解、准出条件、进度表 | M9 开发推进时按阶段更新 |

## 兼容性优先级（硬性准则）

所有功能与优化改动，**以在 OPPO 系统（ColorOS）及大多数 Android 系统上稳定运行为首要原则；鸿蒙（HarmonyOS 4.2，APK 兼容层）适配为次要原则**。

- **取舍**：两者实现方式冲突时，选在 OPPO / 主流 Android 上更稳的方案；鸿蒙只做兼容兜底（权限失败回落、路径不可读时重新授权、WebView 内核降级等），不得为鸿蒙引入影响 Android 的分支、额外权限或额外弹窗。
- **验证顺序**：先按 Android（优先 OPPO 真机）走查通过，再做鸿蒙 4.2 兼容确认；未在 Android 验证的改动，不因「鸿蒙可用」而放行。
- **性能与内存**：新增的读取/解析链路不得抬高 Android 侧峰值内存或增加启动开销；大文件（PDF / EPUB）按「峰值 ≈ 1 份文件大小」设计，禁止分块累积后再整体拷贝。

## 技术决策（已定，勿改）

技术栈与 abts 项目对齐（实战验证过的听书场景选型）：

- **播放内核**：`media_kit`（+ `media_kit_libs_audio`）—— CDN 取流必须带 UA/Referer 头，`open(url, httpHeaders:)` 原生支持；**不用 just_audio**
- **状态管理**：`provider`；**本地存储**：`shared_preferences`（JSON，不用 SQLite）；**HTTP**：`dio`
- **后台/锁屏**：`audio_service`；**音频焦点**：自建原生 MethodChannel（参考 abts `audio_focus.dart`）
- **架构分层**：`lib/{app,features,core/{api,data,domain,services}}`（见 PRD §7.1），B 站接口全部收敛在 `core/api`，禁止散落业务代码
- **播放地址**：URL 只存内存（90 分钟有效），**永不落库**；持久化层只存 bvid/cid
- 本地仓库结构参照 abts 的 `core/network`（bili_client / wbi_signer / api_config 三件套）


## 开发顺序与硬性约束

1. 按 `docs/milestones.md` 顺序推进：M0 冒烟验证 → M1 骨架 → M2 播放核心 → M3 发现页 → M4 书架 → M5 我的 → M6 儿童模式 → M7 验收。**前一里程碑准出条件未过，不进入下一里程碑**。
2. M2 播放核心是关键路径；实现必须覆盖 PRD §5.4 的 P-01~P-08，准出按条实测。
3. 涉及 B 站接口时遵守既有风控方案（abts 已实现）：450ms 全局节流、-412/-352 阶梯退避、WBI key 日刷新——**不要绕过或另起一套**。
4. 儿童模式 = 主题皮肤 + 白名单内容过滤，**不做**防沉迷/家长控制/操作限制。
5. 每个功能完成后对照 PRD 对应验收标准自测；里程碑收尾更新 `docs/milestones.md` 进度表（⬜/🚧/✅/⏸/❌）。
6. Git：一分支一里程碑（`feat/m2-play-core`），准出合并主干打 tag（`m2`、`m3`…）。
7. 开发调试产生的临时截图都放在docs/shortscreen目录下

## 关键风险提醒（详见 PRD 第 2 章）

- **R1** 接口随时改版 → 接口路径/签名集中在 `core/api`，预留远端配置热修复；
- **R2** 风控 → 严禁高频无节流请求；测试时用退避，不硬刷；
- **R5** 播放地址过期 → 必须实现"403/超时自动重取地址并 seek 回原位"；
- **R3** 版权 → 仅在线播放、不二次分发，关于页免责声明必留。

## 项目 Logo

- **存放目录**：`E:\www\kele-audio\assets\icons` —— 统一存放项目 logo 图片（docs 只放介绍说明文档）。
- 若当前已有图片尺寸无法满足应用图标、启动页、商店上架等不同使用场景的需求，可基于现有 logo 生成更多尺寸的版本，放入该目录以满足不同用途。

## 环境

- Flutter 3.38.x（Dart 3.10+）、JDK 17、Android SDK；构建：`flutter build apk --release`（项目为单包名 `com.kele.audio`，debug/profile 用 dev-key 调试 keystore 签名，release 用正式 key.properties）
- 平台范围：**仅 Android**（API 26+），iOS/Windows 不做；鸿蒙 HarmonyOS 4.2 通过 APK 兼容层运行，属次要适配目标（见「兼容性优先级」）。

## 5. 常用服务与工具路径

环境里**没有把 Android SDK 加入 `PATH`**（也没设 `ANDROID_HOME` / `ANDROID_SDK_ROOT`），所以 `adb` 直接打命令找不到，每次都要手动定位。已确认的固定路径如下：

- **Android SDK 根目录**：`E:\android-sdk`
- **adb 可执行文件**：`E:\android-sdk\platform-tools\adb.exe`
  - 调用示例（PowerShell）：`& 'E:\android-sdk\platform-tools\adb.exe' -s <device> <cmd>`
- **Flutter 会自动识别该 SDK**（无需环境变量），`flutter devices` / `flutter run` / `flutter build` 无需额外配置。
- 真机走查时优先用 `adb` 驱动（单步 `input tap` / `input swipe` + `screencap` + `pull` 截图对照），比盲猜屏幕坐标更可靠；`uiautomator dump` 在 Flutter 语义树下不稳定，以截图为准。

### 已连接真机

- 设备型号/序列号：`PKC110` / `HMQO4DPJC6MZXOZD`（Android 17，分辨率 1080×2376，密度 480）。
 