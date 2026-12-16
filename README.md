<div align="center">

# ZReel for macOS

**暗房胶片私人影院 × 115 云盘多季同步 × Rust P2P 边下边播 × HLS 广告剔除代理 × 零 Key 豆瓣/IMDb 刮削 × 暗房 ZIP/CBZ 漫画阅读**

*A local-first native macOS Cinema Darkroom personal theater & media workstation — combining a 35mm filmstrip library, 115 Cloud Drive multi-season TV sync, Rust `librqbit` P2P HTTP 206 streaming, an HLS ad-stripping proxy, zero-API-key Douban/IMDb enrichment, IPTV EPG, 10-band Audio DSP, and a zero-extraction ZIP/CBZ comic reader.*

[![Website](https://img.shields.io/badge/Website-GitHub%20Pages-E8A849.svg?style=flat-square)](https://kaelzhang321.github.io/ZReel/)
[![License: MIT](https://img.shields.io/badge/License-MIT-39C573.svg?style=flat-square)](./LICENSE)
[![Platform](https://img.shields.io/badge/macOS-14.0%2B%20(Sonoma%2B)-090A0D.svg?style=flat-square&logo=apple)](https://developer.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B%20%7C%20SwiftUI%20%7C%20SQLite%20FTS5-F05138.svg?style=flat-square)](https://swift.org/)
[![Rust](https://img.shields.io/badge/Engine-Rust%20Sidecar%20(librqbit)-4CC9F0.svg?style=flat-square)](https://www.rust-lang.org/)
[![Tests](https://img.shields.io/badge/Tests-51%20Passed-39C573.svg?style=flat-square)](./macos/Tests/ZReelCoreTests/ZReelCoreTests.swift)
[![爱发电](https://img.shields.io/badge/爱发电-支持作者-946CE6.svg?style=flat-square)](https://ifdian.net/a/kaelzhang)

<br/>

<img src="docs/screenshots/hero-banner.png" alt="ZReel v1.6 Cinema Darkroom Overview" width="100%" />

<br/>

**[🌐 访问项目官网（GitHub Pages）](https://kaelzhang321.github.io/ZReel/)** &nbsp;·&nbsp; **[🎞 在线体验暗房交互原型](https://kaelzhang321.github.io/ZReel/prototype/zreel-darkroom-prototype.html)** &nbsp;·&nbsp; **[🛠 源码一键打包 `.app / .dmg`](#快速构建与打包--build--package)** &nbsp;·&nbsp; **[❤️ 爱发电赞助](https://ifdian.net/a/kaelzhang)**

</div>

---

## 界面预览 / Screenshots

> 以下截图均采用脱敏示例数据按 ZReel 原生 **Cinema Darkroom（暗房黑 `#090A0D` × 钨丝琥珀金 `#E8A849`）** 视觉规范渲染，零个人隐私数据泄露。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/01-darkroom-library.png" alt="35mm 暗房影库与多源评分墙" width="100%" /><br/>
      <b>1. 35mm 暗房影库 &amp; 多源评分墙</b><br/>
      <sub>胶片带 / 网格 / 年份时间线三视图 · 智能动态片单 · IMDb 174万离线评分</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/02-cloud115-tv-unify.png" alt="115 云盘多季分集与文件夹辅助改名" width="100%" /><br/>
      <b>2. 115 多季分集 &amp; 文件夹辅助纠偏</b><br/>
      <sub>体积/时长过滤广告特典 · SE01.01/SxxExx 自动归集 · 目录名一键改名匹配</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/03-theater-player.png" alt="影院剧场与 10 段 Audio DSP" width="100%" /><br/>
      <b>3. 影院剧场 &amp; 10 段 Audio DSP</b><br/>
      <sub>FFmpeg 无损 Remux · 10 段 Biquad EQ · 双语字幕 · 跳过片头片尾 · 热力进度条</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/04-magnet-browser.png" alt="X 光磁力猎手浏览器" width="100%" /><br/>
      <b>4. 磁力猎手浏览器 &amp; 豆瓣协同同步</b><br/>
      <sub>广告域名拦截 · 页面磁力/裸 InfoHash 自动嗅探 · 一键秒播或推送 115</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/05-discover-hls-iptv.png" alt="热门发现、HLS 去广告代理与 IPTV EPG" width="100%" /><br/>
      <b>5. 热门发现 × HLS 去广告 × IPTV EPG</b><br/>
      <sub>豆瓣/Bangumi 热门榜单 · Rust HLS 广告剔除与 MP4 导出 · M3U + XMLTV 节目单</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/06-comics-sync-offline.png" alt="暗房 ZIP/CBZ 漫画阅读器与跨设备同步" width="100%" /><br/>
      <b>6. 暗房 ZIP/CBZ 漫画 &amp; 跨设备同步</b><br/>
      <sub>零解压直读 ZIP/CBZ · 单页/双页日漫/条漫 · iCloud/WebDAV · Kodi .nfo &amp; DLNA</sub>
    </td>
  </tr>
</table>

---

## 系统架构 / System Architecture

ZReel 采用 **原生 SwiftUI/AppKit 前端 + 无第三方强依赖 `ZReelCore` + 独立 Rust 流媒体 Sidecar（`zreel-engine`）** 的本地优先架构。全部片库数据与观影/阅读进度持久化于本地 SQLite（WAL + FTS5 全文检索），敏感凭证（115 Cookie、API Key、WebDAV 密码）均由 macOS Keychain 加密托管，零中心服务器。

```mermaid
flowchart TD
    subgraph App["ZReelApp · 原生 macOS 暗房界面（27 Swift files）"]
        Lib["放映室 Library<br/>35mm 胶片带 · 网格 · 时间线 · 改名纠偏"]
        Theater["影院剧场 Theater<br/>硬件解码 · 10段 EQ · 双语字幕 · 悬浮微窗"]
        Browser["磁力猎手 / 发现 / IPTV / 暗房漫画<br/>WKWebView 嗅探 · 豆瓣协同 · ZIP/CBZ 阅读"]
    end

    subgraph Core["ZReelCore · 业务逻辑与媒体服务层（36 Swift files）"]
        Parser["片名与剧集引擎<br/>MediaFilenameParser · EpisodeOrderingService"]
        Meta["零 Key 多源刮削<br/>Douban + IMDb + 174万离线库 + 可选 TMDB/OMDb"]
        Cloud["115 云盘 &amp; 本地扫描<br/>Cloud115Service · FSEventsDirectoryWatcher"]
        Media["音视频与漫画引擎<br/>AudioDSPProcessor · FFmpegRemux · ZipComicArchive"]
        Sync["跨设备互通<br/>iCloud / WebDAV 快照 · Kodi .nfo · DLNA SSDP"]
    end

    subgraph Engine["zreel-engine · Rust 流媒体 Sidecar（9 Rust files · 127.0.0.1 Bearer Token）"]
        P2P["librqbit P2P 引擎<br/>TCP+uTP · 256 Peers · HTTP 206 Range 吐流"]
        HLS["HLS 广告切片剔除代理<br/>实时重写 m3u8 剥离插播广告 · 离线 MP4 导出"]
    end

    subgraph Local["本机持久化（Zero Central Server）"]
        DB[("SQLite WAL + FTS5<br/>片库 · 多源 · 分集 · 演职员 · 174万评分")]
        KC["macOS Keychain &amp; SHA-256 海报磁盘缓存"]
    end

    Lib & Theater & Browser --> Core
    Core <-->|"127.0.0.1 REST + SSE"| Engine
    Core --> DB & KC
    Theater -->|"HTTP 206 / HLS / 本地直读"| Engine
```

---

## 核心特性（v1.6） / Key Features

### 1. 35mm 暗房胶片影库 × 零 Key 多源元数据
- **全幅 35mm 胶片导览带**：支持 Light Table 灯箱、海报网格与年份时间线三视图，自动提取海报主色调渲染暗房环境微光（Ambient Glow）；支持 `←` `→` 切胶片、`↵` 立即放映与顶部即时搜索。
- **1:N 多片源聚合**：同一作品自动聚合本地硬盘、115 云端、HLS 点播与磁力 P2P 多个版本；支持自定义片单与**动态智能片单**（按豆瓣分、4K、本地就绪实时筛选），点击导演/主演可反查全部关联藏片。
- **零 API Key 开箱刮削**：默认直连豆瓣公开通道 + IMDb + **174 万条 IMDb 官方离线评分库**（流式导入 `title.ratings.tsv.gz`），自动输出 IMDb + 豆瓣 + 个人星标三元评分票根；可选配置免费 TMDB / OMDb Key 同步烂番茄与 Metascore。

### 2. 115 网盘多季同步、广告过滤 & 文件夹辅助统一
- **体积 + 时长双重广告过滤**：递归扫描 115 目录时自动解析 `play_long` 时长与文件体积，过滤 `< 150MB` 或 `< 10 分钟` 电影片段、`< 40MB` 或 `< 3 分钟` 剧集短片、以及特典/花絮/预告/发布页等垃圾文件与同目录伴随小片段。
- **中英文全格式剧集归集**：精准识别 `S01E02`、`SE04.24`、`第一季第01集`、`第一季01集`、`不死法医01` 等常见命名，并以 115 剧集目录优先统一合集；支持将平铺多源一键展开为标准分季选集卡片。
- **115 文件夹辅助改名纠偏**：详情页新增显眼 **「改名 / 匹配」** 入口（网格/时间线/胶片带右键同样直达），自动拉取该片在 115 的真实目录路径，支持一键采用目录名并同时搜索豆瓣中文 + IMDb + TMDB 候选重新绑定。

### 3. Rust `librqbit` P2P 边下边播 & 磁力猎手浏览器
- **高性能 Rust 流媒体 Sidecar**：内嵌 `zreel-engine`（TCP+uTP 监听、`peer_limit=256`、`request_window=256`、6s 快速建连与动态公网 Tracker），通过本机 `127.0.0.1` Bearer Token 鉴权的 HTTP 206 Range 吐流，支持头尾元数据优先调度与边下边播缓存转存本地。
- **X 光磁力嗅探浏览器**：内置轻量 `WKWebView` 与广告域名拦截，自动嗅探页面 `magnet:?`、40 位裸 InfoHash 与 `.torrent` 种子（支持 BT v1 & v2 SHA-256）；支持浏览豆瓣时一键本机协同同步个人片单与评分，或将磁力一键推送到 115 网盘离线秒传。

### 4. 影院级播放 × FFmpeg 无损 Remux × 10 段 Audio DSP
- **全格式硬解与实时转封装**：内置 `FFmpegRemuxStreamBridge`，遇到 MKV / DTS-HD 等封装自动零重编码实时转封装流畅起播，支持多片源无感热切与单片源断点记忆。
- **专业音频与字幕引擎**：纯原生 10 段 Biquad 参数均衡器（`AudioDSPProcessor`）、夜间模式软拐点动态压缩、最高 200% 软件增益、环形缓冲音频延迟校准；自动发现相邻/内嵌中文字幕（优先中文，跳过图形字幕）、支持 SRT/VTT/ASS 双语渲染与 OpenSubtitles 在线匹配。
- **追剧细节打磨**：A-B 片段复读、片头/片尾自动跳过策略、剧场内快速选集与自动连播、IINA / mpv / VLC 快捷键预设切换，离开剧场自动缩为角落悬浮微窗不断流。

### 5. 热门发现 × HLS 去广告代理 × IPTV 直播 EPG
- **热门发现与点播聚合**：内置豆瓣标签热门榜单、Bangumi 每日放送与 Apple CMS VOD 订阅源，发现好片一键搜源入库。
- **Rust 本地 HLS 广告剔除代理**：实时重写 `.m3u8` 清单并剥离 `#EXT-X-DISCONTINUITY` 插播广告分片，支持一键将纯净流离线归档为本地 MP4。
- **IPTV 直播工作区**：支持自定义 M3U 频道订阅与 XMLTV 节目单（EPG）解析，实时展示当前播出与下一档节目。

### 6. 暗房 ZIP/CBZ 漫画阅读器 & 跨设备生态同步
- **批量漫画导入与暗房阅读**：支持直接拖入或批量递归导入 `.zip` / `.cbz` 漫画目录，原生零解压内存读取（`ZipComicArchive`）、自然页序排序、自动过滤 `__MACOSX` 垃圾项并提取首图作封面；阅读器支持单页 / 双页日漫从右到左 / 条漫纵向滚动与页码续读。
- **跨设备同步与家庭影院互通**：内置 iCloud Drive 快照同步、WebDAV/NAS 同步（兼容群晖 / Alist / Nextcloud）、Kodi / Jellyfin `.nfo` 批量导出、DLNA/UPnP 局域网自动发现投屏与独立应用密码锁。

---

## 工程与性能指标 / Engineering & Benchmarks

| 工程维度 | 实现方案 | 实测指标 |
| :--- | :--- | :--- |
| **片库批量装配** | SQLite WAL 模式 + 消除 N+1 批量联表聚合（含评分/片源/分集/演职员） | 500 部影片装配 **`< 150 ms`** |
| **片名解析评测** | 200 组真实中英文发行版样本（4K/DV/HDR10+/网站标签/多季）回归测试 | 准确率 **`≥ 96%`**，单条 **`< 5 ms`** |
| **离线评分索引** | 流式解压同步 IMDb 官方 `title.ratings.tsv.gz` 写入 SQLite 主键表 | **`174 万+`** 条毫秒级本地反查 |
| **P2P 并发调度** | Rust `librqbit` 256 Peers + 6s 快连 + 60s 动态 Tracker 补播 | HTTP 206 Range 边下边播与任意拖拽 |
| **自动化测试** | SwiftPM `ZReelCoreTests` + Rust `cargo test` GitHub Actions CI | **`51 / 51`** 单元测试全通过 |

---

## 仓库结构 / Project Structure

当前仓库包含 **63 个 Swift 源文件**（`ZReelApp` 27 + `ZReelCore` 36）、**9 个 Rust 源文件**与 **51 项核心单元测试**：

```text
ZReel/
├── docs/
│   ├── index.html                              # GitHub Pages 项目官网介绍页（暗房/浅色双主题）
│   ├── screenshots/                            # 脱敏高清界面展示图（hero + 6 大核心界面）
│   ├── prototype/zreel-darkroom-prototype.html # 可直接打开的高保真交互概念原型
│   ├── PRD.md                                  # 产品方案与技术架构文档
│   └── UI_UX_DESIGN.md                         # 暗房胶片 UI/UX 设计规范
├── macos/
│   ├── Package.swift                           # SwiftPM 工程（默认零第三方 Swift 依赖）
│   ├── Sources/ZReelCore/                      # 模型、SQLite FTS5、115/豆瓣/IMDb/IPTV/漫画/DSP 服务
│   ├── Sources/ZReelApp/                       # 原生 SwiftUI 暗房界面与状态编排
│   ├── Tests/ZReelCoreTests/                   # 51 项核心自动化单元测试
│   └── scripts/build-app.sh                    # 一键构建并签名 ZReel.app（含 Rust Sidecar）与 ZReel.dmg
├── engine/
│   ├── Cargo.toml                              # Rust 流媒体 Sidecar（librqbit + HLS 广告剔除代理）
│   └── src/                                    # 本地 HTTP 206 Range、SSE 进度流与代理模块
└── .github/
    ├── FUNDING.yml                             # GitHub Sponsor 爱发电赞助配置
    └── workflows/ci.yml                        # macOS Swift + Rust 自动化 CI
```

---

## 快速构建与打包 / Build & Package

### 环境要求
- macOS 14.0 (Sonoma) 及以上，Xcode 15+ / Swift 5.9+
- Rust 工具链（`cargo` / `rustc`，可通过 `rustup` 安装）

### 1. 运行自动化测试
```bash
git clone https://github.com/KaelZhang321/ZReel.git
cd ZReel

# Rust 引擎单测
(cd engine && cargo test)

# Swift 核心库 51 项单测
(cd macos && swift test)
```

### 2. 一键打包原生 `.app` 与 `.dmg`
```bash
./macos/scripts/build-app.sh
open macos/dist/ZReel.app
```

> **macOS 首次打开提示**：本地开源打包采用 Ad-hoc 签名，首次打开如遇系统提示“无法验证开发者”，右键点击 `ZReel.app` 选择「打开」，或在终端执行：
> ```bash
> xattr -dr com.apple.quarantine /Applications/ZReel.app
> ```
> （可选）如需启用外部 `KSPlayer` 渲染内核，构建时可附加环境变量 `ZREEL_ENABLE_KSPLAYER=1`。

---

## 赞助与支持 / Support & Sponsor

**ZReel** 基于 MIT License 永久免费开源，**不包含任何广告、内购、功能锁或追踪 SDK**。如果你喜欢这款暗房私人影院工具，欢迎通过以下方式支持持续维护与新特性开发：

- ⭐ **点亮 Star / 分享推荐**：给仓库点一颗 Star，或推荐给同样热爱高清影音与本地优先工具的朋友；
- 🐛 **反馈与共建**：欢迎通过 Issues 反馈 Bug、提出建议或提交 Pull Request；
- ☕ **爱发电请作者喝杯咖啡**（支持微信支付 / 支付宝，无需额外注册即可赞助）：

<a href="https://ifdian.net/a/kaelzhang" target="_blank">
  <img src="https://img.shields.io/badge/爱发电%20Afdian-赞助支持%20ZReel-946CE6?style=for-the-badge&logo=buymeacoffee&logoColor=white" alt="在爱发电支持 ZReel" />
</a>

> 也可以点击仓库顶部或右侧栏的 **❤️ Sponsor** 按钮直达赞助页：`https://ifdian.net/a/kaelzhang`。

---

## 法律免责声明与商标声明 / Legal Disclaimer & Trademark Notice

1. **通用工具与合法用途 / Lawful & Personal Use Only**：  
   ZReel 是一款**通用本地媒体库管理软件、漫画阅读器、网页浏览器与 BitTorrent 协议客户端**。本软件**不内置、不托管、不索引、不推荐**任何受版权保护的影视、直播或漫画资源站点。用户在使用本软件访问网络内容、解析种子、连接个人云盘或管理本地媒体时，须严格遵守所在国家及地区的法律法规与目标平台服务条款，一切使用责任由使用者自行承担。
2. **无官方关联 / Non-Affiliation**：  
   macOS、Apple、IMDb、TMDB、Douban（豆瓣）、115、Kodi、Jellyfin、VLC、IINA 等名称均为各自权利人的商标或注册商标，本项目与上述公司或平台无任何隶属、背书或合作关系。
3. **本地隐私保障 / Local-First Privacy**：  
   所有片库数据库、浏览记录与个人凭证均存储在用户本机，项目不包含任何远端统计上报或云端中转服务器。

## License

MIT License © 2026 [KaelZhang321](https://github.com/KaelZhang321) — 详见 [LICENSE](./LICENSE)。
