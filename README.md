# ZReel

> **Cinema Darkroom × Spatial Command Deck**  
> 一款面向影迷与高清影音爱好者的**本地优先磁力影院浏览器** —— 将内置磁力嗅探浏览器、Rust P2P 边下边播引擎、KSPlayer 全能媒体播放器与多源评分（IMDb / 豆瓣 / TMDB）个人电影库融为一体。

[![Platform](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B%20SwiftUI-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Rust](https://img.shields.io/badge/Engine-Rust%20Sidecar-000000?logo=rust)](https://www.rust-lang.org/)
[![License: MIT](https://img.shields.io/badge/License-MIT-e8a849.svg)](./LICENSE)

---

## 核心理念与亮点

ZReel 打破传统影库（Infuse/Plex）、浏览器（Chrome/Safari）、播放器（VLC/IINA）与下载器（qBittorrent）割裂的体验，采用原创的 **「暗房胶片 × 悬浮磁力指挥舱」** 设计语言：

- **零侧边栏三态空间拨盘**：在 **放映室（Library）**、**磁力猎手（Browser）**、**影院剧场（Theater）** 之间无感切换；切离剧场时自动缩为角落 **悬浮影院微窗** 不断流。
- **35mm 胶片灯箱 & 片源卡带仓**：以作品为中心 1:N 聚合本地硬盘视频、多个磁力片源以及**批量导入的 ZIP/CBZ 漫画**，配备动态海报环境微光（Ambient Glow）与 **IMDb + 豆瓣 + 个人星标三元评分票根**。
- **ZIP/CBZ 漫画批量导入 & 暗房阅读器**：支持多选或拖拽 `.zip`/`.cbz` 文件及**包含 ZIP 漫画的嵌套文件夹**一键递归导入，自动按目录归组、去重、提取首页封面与氛围光，并提供零磁盘解压的原生单页/双页/条漫阅读器与页码断点记忆。
- **X 光磁力雷达浏览器**：内置 `WKWebView` 轻量浏览器 + 广告弹窗过滤 + 页面 `magnet:`/`.torrent` 自动嗅探，将杂乱磁力实时转译为带评分、4K/HDR 徽章与健康度的可播卡片；浏览豆瓣时支持本机协同同步片单。
- **VLC 级全能播放器 + P2P 脉搏热力进度条**：以 `KSPlayer` 为 macOS 主力内核（原生 HDR10 / Dolby Vision / Atmos + FFmpeg 全格式），支持画面调校、10 段音频 EQ、200% 音量增益、双语字幕与在线匹配，进度条可视化呈现 Rust Sidecar 分段缓冲状态。
- **本地优先 · 跨平台核心架构**：所有数据存储于本地 SQLite（FTS5 全文检索），无中心服务器；P2P 流式引擎以独立 **Rust Sidecar** 实现（通过 `127.0.0.1` HTTP 206 Range 吐流），为未来扩展 Windows/Linux 预留标准边界。

---

## 系统架构

```mermaid
flowchart TD
    UI["ZReelApp (SwiftUI / AppKit 暗房胶片界面)"] --> Core["ZReelCore (Swift Package)"]
    Core --> DB[("SQLite + FTS5 通用电影库")]
    Core --> Player["PlayerEngine (KSPlayer 原生 HDR/DV 抽象层)"]
    Core <-->|"127.0.0.1 REST + Bearer Token"| Engine["zreel-engine (Rust Sidecar · HTTP 206 Range / rqbit)"]
    Player -->|"HTTP Range 流"| Engine
    Player -->|"本地文件 I/O"| Disk[("本地磁盘 / NAS")]
```

---

## 仓库结构

```text
ZReel/
├── docs/
│   ├── PRD.md                                 # 完整产品方案与技术架构文档
│   ├── UI_UX_DESIGN.md                        # 原创暗房胶片 UI/UX 设计规范
│   └── prototype/zreel-darkroom-prototype.html # 高保真可交互 HTML 概念原型（浏览器直接打开体验）
├── macos/
│   ├── Package.swift                          # SwiftPM 工程 (ZReelCore + ZReelApp + Tests)
│   ├── Sources/ZReelCore/                     # 数据模型、SQLite、BencodeParser、片名清洗、Sidecar 客户端
│   ├── Sources/ZReelApp/                      # 暗房胶片 SwiftUI 原生三态空间界面
│   ├── Tests/ZReelCoreTests/                  # Swift 单元测试
│   └── scripts/build-app.sh                   # 一键打包 ZReel.app (含 Rust Sidecar) 与 ZReel.dmg
├── engine/
│   ├── Cargo.toml                             # Rust 流媒体 Sidecar (zreel-engine)
│   └── src/main.rs                            # 本地 HTTP 控制面 + HTTP 206 Partial Content 流式骨架
└── .github/workflows/ci.yml                   # macOS Swift + Rust 自动化 CI
```

---

## 快速开始

### 1. 预览高保真交互原型
直接在浏览器打开 [`docs/prototype/zreel-darkroom-prototype.html`](./docs/prototype/zreel-darkroom-prototype.html) 即可体验完整三态空间交互。

### 2. 运行 Rust 流媒体 Sidecar 引擎
```bash
cd engine
cargo test
cargo run -- --port 19527
```

### 3. 运行 Swift 核心单元测试 & 启动原生 macOS 应用
```bash
cd macos
swift test
swift run ZReel
```

### 4. 构建与打包原生 `.app` 与 `.dmg`
```bash
./macos/scripts/build-app.sh
open macos/dist/ZReel.app
```

---

## 路线图

- [x] **Phase 0（当前）**：产品方案、暗房胶片 UI/UX 规范、可交互原型、SwiftUI 三态空间骨架、`ZReelCore` 通用片库与 Bencode/片名解析器、Rust HTTP Range Sidecar 骨架
- [ ] **Phase 1（v0.5 MVP）**：接入 `rqbit` 完整 P2P 边下边播与头尾分片调度、接入 `KSPlayer` 完整渲染管线、TMDB + IMDb 官方离线评分库同步、本地目录 `FSEvents` 监听
- [ ] **Phase 2（v1.0）**：VLC 级 10 段 EQ / 画面滤镜 / 在线双语字幕搜索、豆瓣内置浏览器协同同步、多文件剧集自动选集与缓存转存本地
- [ ] **Phase 3（v1.5+）**：Torznab / RSS 插件源、AirPlay / DLNA 投屏、iCloud / WebDAV 元数据同步

---

## 免责与合规声明

ZReel 是一款**通用网页浏览器、BitTorrent 协议客户端与本地媒体库管理工具**。本软件**不内置、不托管、不推荐**任何受版权保护的影视索引或磁力资源站点。用户在使用本软件访问网络内容、解析种子或管理本地媒体时，须自行遵守所在国家及地区的法律法规。

## License

MIT License © 2026 [KaelZhang321](https://github.com/KaelZhang321)
