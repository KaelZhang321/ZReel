# 独立磁力影院浏览器（暂定名：ZReel）产品方案与技术架构（PRD）

> **文档状态**：v1.1（技术选型已定稿：KSPlayer + Rust `rqbit`）  
> **目标形态**：macOS 原生客户端起步（SwiftUI + KSPlayer + Rust `rqbit` Sidecar），融合“轻浏览器磁力嗅探 + 聚合海报墙片库 + VLC 级全能播放器 + P2P 边下边播引擎”  
> **与现有项目关系**：完全独立的通用院线电影/剧集库，复用现有 ``macos/AVBook`` 的 SwiftPM 分层工程、SQLite 管理模式、``BencodeParser.swift`` 与 ``LocalDirectoryScanner.swift`` 思路，不耦合原 AVBook 16 表结构。

---

## 1. Executive Summary（执行摘要）

### 1.1 Problem Statement（核心痛点）
影视发烧友在获取、观看与整理高清电影时，工作流高度割裂：需要在普通浏览器中忍受弹窗广告搜索磁力链接 → 复制到 BT 下载器等待完整下载 → 手动重命名并放入硬盘 → 用 Infuse/Plex/Kodi 刮削海报 → 再用 VLC/IINA 播放并手动找外挂字幕 → 最后去豆瓣/IMDb 标记“看过”与评分。整个链路横跨 4~5 个工具，磁力资源难以即时预览验片，也无法与本地影片统一形成可检索、带权威评分的个人电影库。

### 1.2 Proposed Solution（产品方案）
打造一款**本地优先、零中心化服务器依赖**的独立桌面产品 **ZReel（ZReel 磁力影院浏览器）**。它将四大核心能力无缝整合为一个原生体验闭环：
1. **带磁力嗅探的内置轻浏览器**：拦截弹窗广告、自动嗅探网页中的 `magnet:` / `.torrent` / `ed2k:`，实现“浏览即嗅探、一点即播、一键入库”。
2. **P2P 边下边播流媒体引擎**：采用跨平台独立核心（Sidecar）实现头尾分片优先与动态 Seek 调度，让磁力/种子像流媒体一样即点即播。
3. **VLC 级全能媒体播放器**：全格式硬解、HDR/Dolby Vision 支持、专业音画/倍速/字幕微调与在线字幕自动匹配，统一承接磁力流与本地视频文件。
4. **多源评分个人电影库**：将“作品（电影/剧集）”与“片源（本地文件/多个磁力）”彻底解耦，自动同步 **TMDB 元数据 + IMDb 评分 + 豆瓣评分/片单**，支持收藏、想看、已看、自定义片单与断点续播。

### 1.3 Success Criteria（可量化成功指标）

| 维度 | 核心指标（KPI） | MVP 目标值 | v1.1+ 稳定目标值 |
| :--- | :--- | :--- | :--- |
| **磁力起播性能** | 健康种子（Peers ≥ 20）点击到首帧出画时间（TTFF） | ≤ 8 秒 | ≤ 4 秒 |
| **拖动响应性能** | 已缓存区间 Seek 延迟 / 未缓存区间 Seek 恢复时间 | ≤ 300ms / ≤ 6 秒 | ≤ 150ms / ≤ 3 秒 |
| **媒体兼容性** | 主流封装（MKV/MP4/AVI/MOV/TS）与编码（H.264/HEVC/AV1）正常播放率 | ≥ 95% | ≥ 99%（含 HDR10 / DV） |
| **刮削与评分准确率** | 标准命名本地文件 & 磁力标题自动匹配 TMDB/IMDb/豆瓣 Top-1 准确率 | ≥ 85% | ≥ 93% |
| **片库检索性能** | 10,000 部电影 + 50,000 条磁力记录下关键词/多维筛选响应时间 | ≤ 150ms | ≤ 50ms（FTS5 索引） |
| **资源占用与稳定性** | 4K HEVC 硬解播放时 Apple Silicon CPU 占用 / 连续播放崩溃率 | CPU ≤ 35% / 崩溃率 < 0.5% | CPU ≤ 20% / 崩溃率 < 0.1% |

### 1.4 现有项目资产复用评估

| 现有仓库资产 | 路径 | 复用决策 | 演进方式 |
| :--- | :--- | :--- | :--- |
| SwiftPM Core/App 分层工程与打包脚本 | ``Package.swift``, ``build-app.sh`` | **直接复用** | 扩展 `build-app.sh` 打包 Sidecar 二进制（BT 引擎）与播放器动态库（`Frameworks/`），增加代码签名与公证流程 |
| Bencode `.torrent` 解析器 | ``BencodeParser.swift`` | **复用并增强** | 补充 BitTorrent v2（SHA-256 `infohash`）、`announce-list` Tracker 提取、私有种子标记（`private=1`）识别 |
| 本地目录扫描器 | ``LocalDirectoryScanner.swift`` | **架构复用，逻辑重写** | 从“正则提取番号”重构为“影视文件名清洗 + 剧集季集解析 + `FSEvents` 实时监听 + 文件指纹去重” |
| SQLite C API 封装 | ``DatabaseManager.swift`` | **模式复用或升级 GRDB.swift** | 强烈建议新库引入 **GRDB.swift**（支持 WAL、Schema 迁移版本控制、FTS5 全文检索与 SwiftUI 响应式观察） |
| AVBook 16 表结构与爬虫 | `database/migrations/`, ``CrawlerService.swift`` | **彻底剥离** | 全新设计通用电影/剧集 Schema 与插件化资源源解析体系 |

---

## 2. User Experience & Functionality（用户体验与功能规划）

### 2.1 User Personas（目标用户画像）
1. **高清影音发烧友（核心用户）**：习惯在资源站寻找 4K Remux / HDR / Dolby Vision 磁力，对画质、音轨、特效字幕、豆瓣/IMDb 高分筛选有极致要求，希望“先边下边播验片，喜欢再永久保存”。
2. **个人片库整理控（收藏用户）**：本地硬盘和移动硬盘里存有数百部电影与美剧/日剧，同时积累了大量磁力书签，渴望像 Infuse / Plex 一样拥有精美海报墙，并把“本地已拥有”和“磁力待观看”统一管理。
3. **效率型轻度观影用户（大众用户）**：不想折腾复杂的 NAS、Docker、qBittorrent + Jackett + Emby 套件，只想打开一个软件，像浏览器一样搜片、点开就能看、看完自动记录评分与进度。

### 2.2 产品信息架构（IA）与核心布局
延续 macOS 原生 `NavigationSplitView` 优雅美学，左侧导航栏划分为五大工作区，并支持“**全局悬浮/独立窗口播放器**”与“**多标签浏览器视图**”无缝切换：

```
ZReel 主窗口
├── 发现与浏览 (Discover & Browser)
│   ├── 磁力浏览器 (多标签 WKWebView + 地址栏嗅探徽章 + 书签/站点导航)
│   ├── 聚合搜索 (跨已配置插件源/RSS 搜磁力 + 关联 TMDB/豆瓣/IMDb 卡片)
│   └── 磁力/种子直通车 (粘贴 magnet:// 或拖入 .torrent 立即解析播放)
├── 我的电影库 (My Library)
│   ├── 首页海报墙 (继续观看 / 最近入库 / 高分精选)
│   ├── 电影 / 剧集 (按类型、年份、豆瓣/IMDb 评分、4K/HDR、本地/磁力多维筛选)
│   ├── 收藏与状态 (收藏 / 想看 Watchlist / 在看 / 已看)
│   ├── 自定义片单 (Collections，如“IMDb Top 250”“周末必看”)
│   └── 本地媒体文件夹 (目录管理、外置硬盘离线状态、一键重新刮削)
├── 传输与缓存 (Transfers & Cache)
│   ├── 正在播放的流 (实时下载/上传速率、Peers、健康度、缓冲区间可视化)
│   ├── 离线缓存/永久下载任务 (支持“流式预览转永久本地保存”)
│   └── 缓存空间管理 (上限策略、自动清理 LRU、保留策略)
└── 独立/内嵌播放器窗口 (Universal Player)
    ├── 统一播放画布 (支持全屏 / 画中画 PiP / 迷你置顶窗)
    ├── 双轨进度条 (播放进度 + BT 已缓冲分段热力图 + 章节节点)
    └── 快捷控制抽屉 (音轨/字幕/在线搜字幕/画面均衡器/播放速度/流状态面板)
```

### 2.3 核心模块 User Stories & Acceptance Criteria（用户故事与验收标准）

#### 模块 A：内置轻浏览器与磁力嗅探（Magnet Browser）
* **Story A1（网页嗅探与一键直播）**：作为观影用户，我想在内置浏览器访问自己收藏的影视资源站时，自动屏蔽骚扰弹窗广告，并一键识别页面里的所有磁力/种子链接直接播放或收藏，而无需来回复制粘贴。
  * **AC**：
    - 支持标准多标签页、前进/后退/刷新、书签栏、历史记录与无痕标签页。
    - 内置 `WKContentRuleList` 广告与恶意跳转弹窗拦截引擎（支持导入 EasyList 精简规则与自定义屏蔽域）。
    - 页面加载完成及 DOM 变更后 500ms 内，通过安全 JS 嗅探器扫描页面内的 `magnet:?xt=...`、`.torrent` URL、`ed2k://` 及纯文本 40 位 InfoHash（可选开启），并在地址栏右侧显示“嗅探面板”角标（展示发现数量）。
    - 点击任意嗅探结果支持 4 个动作：**立即边下边播**、**预览种子内文件树**、**收藏并刮削入库**、**复制链接**。
    - 在网页内直接点击 `magnet://` 或 `.torrent` 链接时，拦截默认跳转并弹出应用内操作浮层。
* **Story A2（聚合源插件与 RSS 追剧）**：作为发烧友，我想通过配置自定义资源源规则（JSON/RSS/Torznab）在软件内一站式搜索影片磁力，而不是逐个打开网页。
  * **AC**：
    - 软件默认**不内置**任何盗版资源站；提供清晰的插件/RSS/Torznab（兼容 Jackett / Prowlarr API）导入界面。
    - 聚合搜索结果自动按分辨率（2160p/1080p）、HDR/DV 标签、体积、做种数（Seeders）解析并支持排序过滤。

#### 模块 B：P2P 磁力边下边播与本地视频统一调度（Streaming & Local Core）
* **Story B1（磁力/种子极速边下边播）**：作为用户，我想点击一个 15GB 的 4K 磁力电影后几秒内就开始播放，并且随意拖动进度条不卡死。
  * **AC**：
    - 支持 `magnet:` URI 与本地 `.torrent` 文件解析；多文件种子自动识别视频主文件（自动过滤 `sample`、`trailer` 及 <50MB 杂项文件），剧集种子自动按 `S01E01` 排序生成选集列表。
    - 自动优先下载文件头部 2% 与尾部 1%（保障 MP4 `moov` 原子与 MKV Cues 索引快速就绪）。
    - 拖动进度条时，BT 引擎在 200ms 内将新播放位置对应的 Piece 窗口设为最高优先级（Time-Critical），并淘汰响应超时（>5s 无数据）的慢 Peer。
    - 进度条上以淡色块可视化呈现当前已下载完成的字节区间（分段缓冲条）。
* **Story B2（边看边存与缓存治理）**：作为用户，我想决定看完磁力电影后是自动释放临时缓存，还是将它永久保留到我的本地电影库。
  * **AC**：
    - 设置项提供缓存上限（默认 20GB，可自定义路径与上限）与 LRU 自动清理策略。
    - 播放中或播完后可点击“**保留到本地片库**”，任务完成后自动移动/硬链接至指定电影目录并将该片源类型从 `magnet` 升级/补充为 `local_file`。
* **Story B3（本地视频即拖即播与目录纳管）**：作为用户，我想直接把本地硬盘或 NAS（SMB）里的视频拖进应用播放，或者添加本地文件夹自动建立海报墙。
  * **AC**：
    - 支持双击关联视频文件、拖拽文件/文件夹到窗口直接播放。
    - 支持添加多个本地/外置硬盘/SMB 挂载目录，使用 macOS `FSEvents` 监听新增/删除；当外置硬盘拔出时，影片卡片标记“离线（磁盘未连接）”而非删除元数据。
* **Story B4（批量导入 ZIP/CBZ 漫画与嵌套文件夹直读）**：作为多媒体收藏用户，我想一次性导入多个 `.zip`/`.cbz` 漫画文件或整个包含 ZIP 漫画的多层文件夹，并直接在应用内免解压阅读。
  * **AC**：
    - 支持文件选择器多选与窗口拖拽导入混合的 `.zip`/`.cbz` 文件及文件夹，递归扫描所有子目录，自动过滤 `__MACOSX`、隐藏文件与不含图片的普通压缩包，并按标准化路径幂等去重。
    - 按父文件夹名称自动归组系列（`series_name`），自然数字排序页码（`2.jpg` 排在 `10.jpg` 之前），提取首张图片缓存为本地封面并自动提取主色用于暗房微光。
    - 内置零磁盘解压的原生暗房漫画阅读器（基于 `FileHandle` 随机读取 Central Directory + Apple `Compression` 流式 Deflate 解码），支持单页、双页跨页、条漫滚动、日漫 RTL/LTR 切换及页码断点持久化。

#### 模块 C：VLC 级全能媒体播放器（Universal Media Player）
* **Story C1（全格式解码与专业视听控制）**：作为专业影迷，我希望播放器拥有不亚于 VLC / IINA 的格式兼容度与精细调节能力，同时在 Mac 屏幕上呈现正确的 HDR / Dolby Vision 色彩。
  * **AC**：
    - **容器与编解码**：完整支持 MKV, MP4, MOV, AVI, FLV, WMV, WebM, TS/M2TS, RMVB；视频解码 H.264, H.265/HEVC (8/10bit), AV1, VP9, MPEG-2；音频解码 AAC, AC3, E-AC3, DTS, DTS-HD MA, TrueHD, FLAC, Opus, MP3。
    - **硬件加速与 HDR**：默认启用 Apple VideoToolbox 硬解，正确支持 HDR10 / HLG / Dolby Vision 色调映射或原生 EDR 渲染，绝不出现偏紫/偏绿或灰蒙色彩失真。
    - **画面工具（VLC 级）**：画幅比（原始/16:9/2.35:1/填充）、画面裁剪、90° 旋转/镜像、亮度/对比度/饱和度/色调/伽马调节、去交错（Deinterlace）、逐帧前进/后退、原分辨率截图。
    - **音频工具（VLC 级）**：多音轨即时切换、10 段音频均衡器（EQ）、软件音量放大（最高 200%）、音画延迟微调（-5s ~ +5s，步进 50ms）、人声增强/动态范围压缩（夜间模式）。
    - **播控体验**：0.25x–4.0x 无级变速（开启 Pitch 音调保持）、A-B 区间循环、MKV 章节列表跳转、记忆上次播放位置、画中画（PiP）、小窗置顶、快捷键预设支持一键切换 `VLC / IINA / PotPlayer / 自定义`。
* **Story C2（全能字幕与在线匹配）**：作为外语电影观众，我希望播放器能完美渲染特效字幕，并在磁力电影没有内封中字时自动帮我匹配并加载字幕。
  * **AC**：
    - 完整支持内封与外挂 `ASS/SSA`（libass 特效渲染）、`SRT`、`VTT`、`PGS`、`VobSub` 字幕，以及种子同目录下的自动挂载字幕。
    - 支持主副双语字幕同时显示、字幕延迟微调（步进 100ms）、字体/字号/颜色/描边/底部边距调整、编码自动探测（解决 GB18030/Big5 乱码）。
    - 内置在线字幕搜索接口（支持 OpenSubtitles API 及可扩展字幕插件），按文件哈希（OpenSubtitles Hash）+ IMDb ID + 片名自动匹配，一键下载并应用。
* **Story C3（投屏与外部兜底）**：作为客厅观影用户，我希望把正在解析播放的磁力电影直接投到电视上，或在极端格式下调用系统里的 VLC/IINA。
  * **AC**：
    - 支持通过内置本地 HTTP 流将视频推送到局域网 **DLNA/UPnP** 设备或 **AirPlay**。
    - 提供“在外部播放器中打开（VLC / IINA / Infuse）”菜单项，传入本地文件路径或 `http://127.0.0.1:<port>/stream/...` URL。

#### 模块 D：收藏、多源评分同步与个人电影库（Cinema Library & Sync）
* **Story D1（作品与片源解耦的个人电影库）**：作为电影收藏者，我想在收藏一部电影后，它能汇总这部电影的本地文件、多个 4K/1080P 磁力源、我的观影状态与笔记，形成统一精美的海报墙。
  * **AC**：
    - 单部影片详情页展示：高清海报/背景图、剧情简介、导演与主演（点击演员可反查库内参演作品）、上映年份、片长、分级、类型标签。
    - **多片源列表**：同一部影片下可挂载多个本地文件与多个磁力源，每个片源带质量徽章（`4K` `DV` `HDR10` `HEVC` `Atmos` `中字` `本地` / `磁力`），支持设“默认片源”与一键切源续播。
    - **个人管理**：支持收藏（星标）、观影状态（想看 / 在看 / 已看）、个人评分（1~10 分或 5 星半星制）、个人观影笔记、自定义片单（多对多关系）与多维筛选排序（按豆瓣分、IMDb 分、上映时间、入库时间、清晰度）。
* **Story D2（IMDb、豆瓣、TMDB 评分自动与协同同步）**：作为影迷，我想在影片卡片和详情页同时看到 **IMDb 评分、豆瓣评分、烂番茄/Metascore（可选）**，并且能把我在豆瓣/IMDb 标记过的历史片单同步进来。
  * **AC**：
    - 影片入库（磁力收藏或本地扫描）时，自动通过 TMDB 获取主元数据与 `imdb_id`。
    - 自动同步 **IMDb 评分与投票数**（通过本地每日增量同步 IMDb 官方公开 `title.ratings.tsv.gz` 数据集 + OMDb 补充，零限流、离线秒查）。
    - 自动同步 **豆瓣评分、评价人数与中文译名/短评精选**：
      - 模式 1（免登录轻量通道）：基于 `imdb_id ↔ douban_id` 映射，经限频缓存队列拉取公开条目摘要。
      - 模式 2（**内置浏览器协同同步 — 核心差异化亮点**）：用户在内置浏览器登录自己的豆瓣/IMDb 账号后，可一键触发“同步豆瓣想看/看过/个人评分”及精准补全缺失豆瓣评分（复用本地浏览器会话，无服务器中转，彻底规避集中 IP 封禁）。
    - 支持一键导入 IMDb Export CSV、豆瓣备份 CSV / 豆瓣同步器导出 JSON、Trakt 历史记录。
* **Story D3（跨设备轻量同步与数据备份）**：作为多台 Mac 用户，我想在台式机和笔记本间同步我的电影库、收藏磁力、评分和播放进度。
  * **AC**：
    - 支持将 SQLite 元数据快照与增量日志通过 **iCloud Drive** 或 **WebDAV**（坚果云/NAS/Nextcloud）自动同步（仅同步元数据与磁力索引，不同步 GB 级视频本体）。
    - 支持一键导出完整片库备份（JSON + SQLite）及生成 Kodi/Jellyfin 兼容 `.nfo` 文件。

### 2.4 Non-Goals（明确不做的边界，保护研发节奏）
1. **不自建中心化内容/资源服务器**：不托管种子索引站、不内置盗版源站、不做中心化账号云存储。
2. **不做重型通用浏览器替代品**：内置浏览器聚焦影视资源浏览与嗅探，不追求 Chrome 插件生态、开发者调试套件、密码管理器或复杂同步生态。
3. **不做云端转码/远程推流服务器**：不做类似 Plex/Emby 的公网远程硬件转码推流（专注本机播放与局域网 DLNA/AirPlay 直推）。
4. **MVP 阶段不做移动端（iOS/Android）与 Windows UI**：但核心 BT 流媒体引擎与 SQLite Schema 保持 100% 跨平台设计，为 v2.0 扩展预留标准接口。

---

## 3. Intelligent Matching, Sniffing & Metadata Strategy（智能识别与同步策略）

虽然本产品以本地确定性规则引擎为主（不强依赖付费云端 LLM），但在“**杂乱文件名/磁力标题清洗**”、“**网页磁力智能关联**”与“**多源评分精准映射**”上存在高度非结构化挑战，需要建立可量化的规则+可选本地小模型混合流水线：

### 3.1 文件名与磁力标题智能解析流水线（Media Parser）
磁力标题与本地视频名常见格式极度混乱，例如：
`[极影] 奥本海默.Oppenheimer.2023.2160p.UHD.BluRay.REMUX.HDR.DV.HEVC.DTS-HD.MA.5.1-FGT.mkv`
`Breaking.Bad.S03E07.One.Minute.1080p.BluRay.x264.chs&eng.mkv`

解析引擎分三阶段执行：
1. **词法切分与技术标签剥离**：提取并结构化技术属性（分辨率 `2160p/1080p`、来源 `BluRay/REMUX/WEB-DL`、动态范围 `DV/HDR10+/HDR`、视频编码 `HEVC/x265/AV1`、音频 `Atmos/TrueHD/DTS-HD`、字幕 `中字/chs/简繁`、压制组名、季集 `S01E02 / EP03 / 第03集`），剥离网站前缀（`[www.xxx.com]`、`阳光电影` 等噪声）。
2. **中英文片名与年份消歧**：分离中文名与原名/英文名 + 上映年份，调用 TMDB Multi-Search，综合标题编辑距离、年份差（±1 年容差）、电影/剧集类型匹配度进行打分排序（Confidence Score 0~100）。
3. **低置信度人工确认队列**：置信度 ≥ 85 自动静默入库；60~84 标记“待确认”角标，在详情页提供 Top-3 候选一键纠偏；< 60 归入“未识别影片”收件箱，支持输入片名 / IMDb ID / 豆瓣链接手动绑定。

### 3.2 评测与质量基准（Evaluation Strategy）
* **测试基准集**：构建包含 **200 条真实样本** 的自动化回归测试集（覆盖：欧美院线电影、华语片、日韩动画/剧集、多季美剧、中英混合带广告前缀的磁力标题、无年份短片名、同名翻拍电影如《沙丘 1984 vs 2021》）。
* **验收门槛**：
  - 技术标签（分辨率/HDR/季集）提取准确率 **≥ 96%**。
  - 标准场景 Top-1 TMDB/IMDb 匹配准确率 **≥ 90%**，Top-3 召回率 **≥ 97%**。
  - 单条本地文件名解析耗时 **≤ 5ms**（纯本地正则/词法状态机，不含网络请求）。

---

## 4. Technical Specifications（技术规格与系统架构）

### 4.1 总体架构设计（macOS 原生 UI + 跨平台核心引擎）

采用 **三层解耦 + 本地 Sidecar 进程** 架构，既保证 macOS 端 SwiftUI 原生质感与低功耗，又确保最复杂的 **P2P 流媒体引擎**、**元数据核心** 未来可以零重写移植至 Windows / Linux。

```mermaid
flowchart TD
    subgraph UI["macOS 原生表现层 (SwiftUI / AppKit)"]
        BrowserUI["内置轻浏览器 (WKWebView + 广告拦截 + 磁力嗅探)"]
        LibraryUI["海报墙电影库 (筛选/片单/评分/详情)"]
        PlayerUI["统一播放器视图 (控制层/双轨进度/字幕样式)"]
        TransferUI["传输与缓存管理面板"]
    end

    subgraph Core["本地业务核心层 (Swift Package: ZReelCore)"]
        Sniffer["磁力/种子嗅探与解析 (BencodeParser v2)"]
        Parser["片名清洗与本地目录监听 (FSEvents)"]
        MetadataHub["元数据与评分同步引擎 (TMDB + IMDb离线库 + 豆瓣协同)"]
        PlayerBridge["PlayerEngine 抽象协议"]
        DB[("SQLite + FTS5 (GRDB.swift)")]
        SyncMgr["轻量同步层 (iCloud / WebDAV)"]
    end

    subgraph Engines["高性能媒体与传输引擎层"]
        direction LR
        MediaEngine["播放器内核: KSPlayer (主) / libmpv (备)"]
        BTSidecar["跨平台 BT 流媒体 Sidecar (Rust rqbit / Go anacrolix)"]
    end

    BrowserUI --> Sniffer
    Sniffer --> MetadataHub
    Sniffer -->|"提交 magnet / .torrent"| BTSidecar
    Parser --> MetadataHub
    MetadataHub <--> DB
    LibraryUI <--> DB
    SyncMgr <--> DB
    TransferUI <-->|"REST / WebSocket (127.0.0.1)"| BTSidecar
    PlayerUI --> PlayerBridge
    PlayerBridge --> MediaEngine
    MediaEngine -->|"本地文件 I/O"| LocalDisk[("本地磁盘 / NAS")]
    MediaEngine -->|"HTTP 206 Range 流"| BTSidecar
    BTSidecar <-->|"DHT / PEX / Trackers / uTP"| P2PNet(("BitTorrent P2P 网络"))
```

### 4.2 核心技术选型深度对比与决策

#### 1) 播放器内核选型：`KSPlayer` vs `libmpv` vs `VLCKit`

| 评估维度 | **KSPlayer**（Apple 原生混合架构） | **libmpv**（IINA 同款内核） | **VLCKit**（libVLC） |
| :--- | :--- | :--- | :--- |
| **底层架构** | FFmpeg 解封装/软解 + AVPlayer/VideoToolbox 原生渲染 | FFmpeg + 自定义 Metal/Vulkan/OpenGL 渲染管线 | libVLC + 较老的渲染桥接层 |
| **HDR10 / Dolby Vision** | **卓越**（支持原生 EDR、DV Profile 5/8.1/7 与 Atmos 透传） | **中等**（色调映射优秀，但丢弃动态 DV RPU 元数据） | **较弱**（DV Profile 5 易出现偏绿/偏紫失真） |
| **格式兼容与 ASS 特效字幕** | 优秀（FFmpeg + libass/KSPlayer 字幕管线） | **顶级**（全格式通吃、libass 特效最强、滤镜/着色器生态最全） | 良好（部分极端编码和现代 SwiftUI 集成偶发闪烁） |
| **VLC 级音画调节（EQ/滤镜/去交错）** | 良好（基础齐全，高级视频滤镜弱于 mpv） | **顶级**（原生支持 10 段 EQ、任意 FFmpeg 滤镜、逐帧步进） | 顶级 |
| **跨平台复用潜力** | 仅限 Apple 生态（macOS/iOS/tvOS/visionOS） | **全平台**（macOS/Windows/Linux 统一 API） | 全平台 |

> [!IMPORTANT]
> **最终架构决策（已确认）：定义 `PlayerEngine` 协议 + MVP 首选 `KSPlayer`**
> - **MVP 主力引擎：`KSPlayer`**（FFmpeg 全格式解封装 + Apple 原生 AVPlayer/VideoToolbox 硬件渲染管线），起步即获得原生级 **HDR10 / HLG / Dolby Vision（Profile 5/8.1/7）与 Dolby Atmos 透传**，以及极佳的 SwiftUI 融合与 Apple Silicon 低功耗体验；同时围绕 KSPlayer 补齐 VLC 级音频 EQ、200% 音量增益、画面调节与双语字幕能力。
> - **跨平台抽象预留**：严格通过 `PlayerEngine` Swift 协议隔离业务与引擎，未来扩展 Windows / Linux 版本或需要极致着色器/滤镜扩展时可无缝接入 `libmpv` 实现。

#### 2) P2P 磁力流式引擎选型：`rqbit (Rust)` vs `anacrolix/torrent (Go)` vs `libtorrent (C++)`

| 评估维度 | **rqbit (Rust)** | **anacrolix/torrent (Go)** | **libtorrent (C++)** |
| :--- | :--- | :--- | :--- |
| **流式 HTTP Range 支持** | **开箱即用原生支持**（内置 HTTP Range 阻塞按需下载 + 内置 UPnP/DLNA） | 成熟（TorrServer 同款底座，需自写轻量 HTTP Range 代理层） | 无内置 HTTP，需自行封装 C++ 绑定与 HTTP 代理 |
| **Seek 与分片调度** | 面向流媒体优化的智能阻塞与优先级切换 | 可高度定制 `Reader` + 预读窗口（Readahead） | **工业级最强**（`request_time_critical_pieces` 截止时间调度+慢节点剔除） |
| **资源占用与打包体积** | 极低内存、单文件原生二进制（~10MB），零运行时依赖 | 较低内存、单文件二进制（~15MB），Go 并发开发效率极高 | C++/Boost 编译链复杂，交叉编译与 Swift 桥接维护成本高 |
| **跨平台能力** | macOS (arm64/x64) / Windows / Linux 一键交叉编译 | macOS / Windows / Linux 一键交叉编译 | 全平台，但构建成本高 |

> [!TIP]
> **最终架构决策（已确认）：Rust (`rqbit`) 独立本地 Sidecar 进程**
> - 以 **Rust (`rqbit`)** 构建轻量独立二进制 `magnet-engine`，打包在 `ZReel.app/Contents/Helpers/magnet-engine`（~10MB，零运行时依赖，天然跨平台支持 macOS/Windows/Linux）。
> - 应用启动时在随机空闲本地端口（带一次性 Bearer Token 鉴权，防止本机其他网页跨域滥用）拉起，退出时优雅关闭。
> - 原生提供标准 `HTTP 206 Partial Content` 边下边播流接口 `/stream/{infohash}/{file_idx}` 与内置 UPnP/DLNA 能力，KSPlayer、客厅电视投屏与外部 VLC 均可无缝消费。

### 4.3 磁力边下边播核心时序（Sequence）

```mermaid
sequenceDiagram
    actor User as 用户
    participant Browser as 内置浏览器/片库
    participant Core as ZReelCore
    participant BT as BT流媒体引擎 (Sidecar)
    participant Player as 播放器 (libmpv/KSPlayer)

    User->>Browser: 点击网页磁力链接 / 片库磁力源
    Browser->>Core: 传递 Magnet URI / .torrent
    Core->>BT: POST /torrents (解析 Metadata & 开启流模式)
    BT-->>Core: 返回文件树 (自动定位最大视频文件 & 内附字幕)
    Core->>BT: 优先预拉取头部 2% + 尾部 1% Pieces
    Core->>Player: 打开流地址 http://127.0.0.1:PORT/stream/{hash}/{idx}
    Player->>BT: GET /stream (Range: bytes=0-...)
    BT-->>Player: 206 Partial Content (实时吐流)
    Player-->>User: 首帧渲染出画 + 展示实时网速/Peers/缓冲条
    User->>Player: 拖动进度条至 01:12:30
    Player->>BT: GET /stream (Range: bytes=OFFSET-...)
    BT->>BT: 切换 Time-Critical Piece 窗口 + 优先下载目标区间
    BT-->>Player: 206 Partial Content (恢复播放)
```

### 4.4 独立电影库数据库设计（ER 图）

核心设计原则：**作品（MediaItem）与片源（MediaSource）1:N 解耦**，同时兼容电影与多季剧集。

```mermaid
erDiagram
    MEDIA_ITEMS ||--o{ MEDIA_SOURCES : "has playable sources"
    MEDIA_ITEMS ||--o{ EXTERNAL_RATINGS : "has multi-site ratings"
    MEDIA_ITEMS ||--o| USER_ACTIVITIES : "has user status & notes"
    MEDIA_ITEMS ||--o{ EPISODES : "has episodes (if TV)"
    EPISODES ||--o{ MEDIA_SOURCES : "maps to episode file/magnet"
    MEDIA_ITEMS }o--o{ COLLECTIONS : "belongs to via COLLECTION_ITEMS"
    MEDIA_ITEMS }o--o{ PEOPLE : "cast & crew via MEDIA_CREDITS"
    MEDIA_SOURCES ||--o| PLAYBACK_PROGRESS : "tracks resume position"

    MEDIA_ITEMS {
        string id PK "UUID"
        string media_type "movie | tv"
        string title "首选中文/本地标题"
        string original_title "原始标题"
        int release_year "上映年份"
        string release_date "YYYY-MM-DD"
        int runtime_minutes "片长"
        text overview "剧情简介"
        string poster_path "本地缓存/TMDB路径"
        string backdrop_path "背景大图"
        string genres_json "类型数组"
        int tmdb_id UK "TMDB ID"
        string imdb_id UK "tt1234567"
        string douban_id UK "豆瓣条目ID"
        datetime created_at
    }

    EXTERNAL_RATINGS {
        string id PK
        string media_id FK
        string source "imdb | douban | tmdb | rt | metacritic"
        float score "标准化或原始分"
        int vote_count "评价人数"
        string extra_json "豆瓣短评/烂番茄认证等"
        datetime synced_at
    }

    MEDIA_SOURCES {
        string id PK
        string media_id FK
        string episode_id FK "剧集单集可为空"
        string source_type "local_file | magnet | torrent"
        text uri "绝对路径或 magnet URI"
        string info_hash "BT InfoHash (可为空)"
        int file_index "多文件种子内索引"
        int64 file_size "文件体积(字节)"
        string resolution "2160p | 1080p | 720p"
        string dynamic_range "DV | HDR10+ | HDR10 | SDR"
        string video_codec "HEVC | AV1 | H264"
        string audio_codec "Atmos | TrueHD | DTS-HD | AAC"
        boolean has_zh_sub "是否已知含中字"
        string source_origin "嗅探来源网页URL或目录ID"
        boolean is_available "本地文件在线/磁力健康状态"
        datetime added_at
    }

    USER_ACTIVITIES {
        string media_id PK,FK
        boolean is_favorite "是否收藏"
        string watch_status "none | wanted | watching | watched"
        float user_rating "个人评分 0-10"
        text notes "个人影评/观影笔记"
        string tags_json "自定义标签"
        datetime watched_at
        datetime updated_at
    }

    PLAYBACK_PROGRESS {
        string source_id PK,FK
        string media_id FK
        double position_seconds "精确断点(秒)"
        double duration_seconds "总时长"
        string audio_track_id "上次选定音轨"
        string subtitle_track_id "上次选定字幕"
        datetime last_played_at
    }

    COLLECTIONS {
        string id PK
        string name "片单名称"
        text description
        boolean is_smart "是否智能筛选片单"
        text smart_rule_json "智能规则JSON"
    }

    PEOPLE {
        string id PK
        int tmdb_person_id UK
        string name
        string avatar_path
    }
```

### 4.5 IMDb / 豆瓣 / TMDB 多源评分同步集成方案

| 数据源 | 获取内容 | 技术实现策略 | 防限流与稳定性设计 |
| :--- | :--- | :--- | :--- |
| **TMDB** | 中英文标题、海报、背景图、简介、演职员、分季分集、`imdb_id` | 官方 REST API v3（支持用户填入自己的免费 API Key 或内置代理池） | 本地持久化缓存 + 图片磁盘 LRU 缓存；ETag 条件刷新 |
| **IMDb** | 权威评分、投票人数 | **主力**：本地后台每日增量拉取 IMDb 官方公开数据集 [`title.ratings.tsv.gz`](https://datasets.imdbws.com/)（解压后仅 ~25MB，导入本地索引表，**0 反爬、0 API 额度消耗、毫秒级查询**）<br>**补充**：OMDb API 按需补充烂番茄/Metascore | 离线优先，断网也能查全球百万部影片 IMDb 评分 |
| **豆瓣** | 豆瓣评分、评价人数、中文译名、个人“想看/看过/评分”双向同步 | **通道 A（免登录）**：通过 `imdb_id` 映射到 `douban_id`，按限速队列（≤ 1 req/3s）拉取公开元数据并长期缓存（热门新片 7 天刷新，老片 90 天刷新）<br>**通道 B（浏览器协同）**：用户在内置 `WKWebView` 登录个人豆瓣账号后，使用用户本机真实浏览器会话抓取个人片单与缺失条目评分 | 完全运行在用户本机，无中心服务器 IP 池被封风险；支持手动粘贴豆瓣 URL 绑定与 CSV 导入兜底 |

### 4.6 安全、隐私与合规设计（Security, Privacy & Compliance）
1. **严格的法律与版权中立定位**（对标 VLC / qBittorrent / Stremio）：
   - 应用本身**不内置、不托管、不推荐**任何受版权保护的资源索引站或磁力列表。
   - 首次启动展示清晰合规声明：明确本工具为通用浏览器、BitTorrent 协议客户端与本地媒体管理工具，用户需自行遵守所在地法律法规。
2. **本地安全与防越权**：
   - 本地 BT Sidecar 监听严格绑定 `127.0.0.1`（禁止默认暴露 `0.0.0.0`），每次启动生成随机高熵 `Auth Token` 供主进程通信；仅当用户显式开启“局域网 DLNA 投屏”时，才对受限白名单流路径开放局域网只读访问。
   - 内置浏览器采用独立沙箱 `WKWebsiteDataStore`（支持一键“无痕模式”和“清除全部 Cookie/缓存/浏览历史”），与系统 Safari 隔离。
3. **P2P 网络隐私保护**：
   - 支持配置 SOCKS5 / HTTP 代理（可区分“仅浏览器/元数据走代理”与“BT 流量走代理”）。
   - 支持强制加密握手（Protocol Encryption）、匿名模式开关及指定网络接口绑定（VPN 断开时自动暂停 BT 传输的 Kill-Switch）。
4. **本地隐私库保护**：
   - 支持基于 macOS Touch ID / 系统密码的应用启动锁或特定私密片单锁定。

---

## 5. Risks & Roadmap（风险分析与演进路线图）

### 5.1 Phased Rollout（分阶段交付路线图）

```mermaid
flowchart LR
    M1["Phase 1: MVP (v0.5)\n核心闭环可播可存\n(6-8 周)"] --> M2["Phase 2: 影院体验完善 (v1.0)\nVLC级播控 + 豆瓣协同 + 剧集\n(6-8 周)"]
    M2 --> M3["Phase 3: 生态与同步 (v1.5)\n插件源 + 投屏 + iCloud/WebDAV\n(4-6 周)"]
    M3 --> M4["Phase 4: 跨平台扩展 (v2.0)\n复用核心引擎拓展 Win/Linux\n(规划中)"]
```

#### Phase 1：MVP（v0.5 — 跑通“搜/嗅探 → 边下边播 → 评分入库”核心闭环）
* **工程基座**：新建独立 SwiftPM 项目 `ZReel`（`ZReelCore` + `ZReelApp`），接入 GRDB.swift SQLite + FTS5，复用并升级 `BencodeParser`。
* **BT Sidecar**：集成 `rqbit`（或 Go `anacrolix`）作为本地 Sidecar，跑通磁力/种子解析、头尾块优先、HTTP 206 Range 边下边播与进度条缓冲可视化。
* **播放器 MVP**：接入 `libmpv`（经 `PlayerEngine` 抽象层），支持主流视频格式硬解、基础播控（倍速/音轨/内封与外挂字幕拖拽/断点续播），同时支持本地视频与磁力流。
* **轻浏览器 MVP**：`WKWebView` 多标签浏览、基础广告弹窗拦截、网页 `magnet:` / `.torrent` 自动嗅探面板，一键播放或收藏。
* **基础电影库**：TMDB 元数据刮削 + IMDb 官方离线评分库集成 + 本地文件夹扫描 + 收藏/想看/已看基础海报墙。

#### Phase 2：公开发布标准版（v1.0 — VLC 级完整能力 + 豆瓣深度打通）
* **播放器完整体**：补齐 VLC 级高级功能（10 段 EQ、200% 音量增益、画面调色/裁剪/旋转/去交错、逐帧、A-B 循环、画中画、VLC/IINA 键位预设）；引入 **KSPlayer 双核切换**（解锁原生 Dolby Vision / Atmos）；集成在线字幕自动搜索与双语字幕渲染。
* **豆瓣与多源评分**：落地“免登录限频 + 内置浏览器登录协同”双通道豆瓣评分同步与片单导入；支持烂番茄/Metascore 补充；上线片名低置信度人工纠偏收件箱。
* **剧集完整支持**：多文件种子自动识别 `SxxExx` 选集、自动连播下一集、按剧集维度归档海报墙。
* **缓存与磁盘治理**：支持“流式预览转本地永久保存”、缓存上限 LRU 自动清理、外置硬盘离线识别。

#### Phase 3：极客生态与多端协同（v1.5）
* **聚合资源插件系统**：支持 Torznab（Jackett/Prowlarr）与用户自定义 JSON/RSS 订阅源，实现应用内跨站磁力聚合搜索与自动追剧。
* **客厅与多端同步**：支持局域网 DLNA / AirPlay 投屏；上线 iCloud Drive / WebDAV 片库、书签与观影进度同步；支持 Touch ID 应用锁与 Kodi `.nfo` 导出。

#### Phase 4：跨平台版图（v2.0 展望）
* 依托已经独立抽离的 **Rust/Go BT 流媒体 Sidecar**、**标准化 SQLite Schema** 与 **`libmpv` 播放内核**，复用 70%+ 核心能力，采用 Tauri / Flutter / 原生前端拓展 Windows 与 Linux 版本。

### 5.2 Technical & Product Risks（核心风险矩阵）

| 风险项 | 严重度 | 触发原因 | 缓解与应对方案 |
| :--- | :---: | :--- | :--- |
| **冷门/死种起播慢或卡顿** | 高 | P2P 网络无做种者、NAT 穿透受阻或 Tracker 失效 | 1. 启动自动拉取公开活跃 Tracker 列表自动注入；<br>2. 实时展示健康度（Peers/速度），死种 15 秒无速度自动提示“切源”或“转后台离线缓存”；<br>3. 未来 v1.5 预留接入 Debrid（如 Real-Debrid/AllDebrid）云端秒播插件接口 |
| **豆瓣反爬与接口变动** | 高 | 豆瓣对未登录频繁请求严格限流或返回验证码 | 不依赖单一公开接口：以 TMDB+IMDb 离线库作为 100% 稳定底盘；豆瓣采用**本地浏览器会话协同 + 长周期本地缓存 + CSV 导入**三层兜底，遇到风控时优雅降级且提示用户在内置浏览器验证 |
| **播放器打包体积与开源协议（GPL/LGPL）** | 中 | `libmpv` / `FFmpeg` 开启部分解码器（如 x264/x265）涉及 GPL 协议传染 | 动态链接（`.dylib` / `.framework`）LGPL 编译版 FFmpeg/libmpv；如项目未来走开源路线（GPLv3/MIT）则彻底无障碍，若走闭源商业化需严格审计编解码器编译开关（仅启用 LGPL 模块 + 系统 VideoToolbox 硬解） |
| **macOS 沙箱与公证限制** | 中 | Sidecar 二进制、外部磁盘扫描、P2P 监听需通过 macOS Gatekeeper / Notarization | 走独立分发（官网 DMG + Sparkle 自动更新，不强上 Mac App Store），开启 Hardened Runtime 并对主程序与 Sidecar 统一签名公证 |
| **网页磁力站点结构千差万别** | 中 | 部分站点采用 JS 加密/延迟加载磁力链接或点击后异步请求 | 嗅探器同时监听：静态 DOM、MutationObserver 动态 DOM、`<a>` 点击事件、`navigator.clipboard` 复制触发（提示快捷播放）以及网络层 `.torrent` MIME 响应拦截 |

---

## 6. 关联设计文档与当前阶段
- **UI/UX 创新交互设计规范**：已独立展开于 [UI_UX_DESIGN.md](./UI_UX_DESIGN.md)（包含「暗房胶片 × 悬浮磁力指挥舱」原创视觉语言、三大空间交互拆解、SwiftUI 组件映射与可交互原型）。
- **已锁定技术栈**：SwiftUI (macOS 14+) + `KSPlayer` + Rust `rqbit` Sidecar + GRDB.swift (SQLite + FTS5) + `WKWebView` 嗅探引擎。
