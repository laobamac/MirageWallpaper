<div align="center">

<img src="Mirage/Mirage%20Wallpaper/Resources/Assets.xcassets/AppIcon.appiconset/icon_512.png" width="120" height="120" alt="Mirage Icon" />

# Mirage

**为 macOS 打造的次世代原生动态壁纸引擎与跨端生态**

*场景 · 网页 · 视频 · 屏保与动态锁屏 · 配套壁纸编辑器 · 安卓客户端互传*

<p>
  <strong>简体中文</strong> &nbsp;·&nbsp;
  <a href="README_EN.md">English</a>
</p>

<p>
  <a href="https://mirage.simplehac.cn">官网</a> &nbsp;·&nbsp;
  <a href="https://github.com/laobamac/MirageWallpaper/releases">下载发行版</a> &nbsp;·&nbsp;
  <a href="#mirage-editor">配套编辑器</a> &nbsp;·&nbsp;
  <a href="#mirage-mobile">配套安卓端</a> &nbsp;·&nbsp;
  <a href="https://github.com/laobamac/MirageWallpaper/issues/new/choose">问题反馈</a>
</p>

<p>
  <a href="https://github.com/laobamac/MirageWallpaper/releases"><img src="https://img.shields.io/github/v/release/laobamac/MirageWallpaper?style=for-the-badge&logo=github&label=Release&color=6366F1" alt="Latest Release" /></a>
  <a href="https://github.com/laobamac/MirageWallpaper/releases"><img src="https://img.shields.io/github/downloads/laobamac/MirageWallpaper/total?style=for-the-badge&logo=github&label=Downloads&color=10B981" alt="Total Downloads" /></a>
  <a href="https://github.com/laobamac/MirageWallpaper/stargazers"><img src="https://img.shields.io/github/stars/laobamac/MirageWallpaper?style=for-the-badge&logo=github&label=Stars&color=F59E0B" alt="GitHub Stars" /></a>
  <img src="https://img.shields.io/badge/macOS-14.2%2B-0F172A?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 14.2+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Intel-1E293B?style=for-the-badge&logo=apple&logoColor=white" alt="Apple Silicon and Intel" />
</p>
<p>
  <a href="https://github.com/laobamac/MirageWallpaper/actions/workflows/build-macos.yml"><img src="https://img.shields.io/github/actions/workflow/status/laobamac/MirageWallpaper/build-macos.yml?branch=main&style=for-the-badge&logo=githubactions&logoColor=white&label=Build" alt="macOS Build Status" /></a>
  <a href="https://github.com/laobamac/MirageWallpaper/actions/workflows/editor-native-arm64.yml"><img src="https://img.shields.io/github/actions/workflow/status/laobamac/MirageWallpaper/editor-native-arm64.yml?branch=main&style=for-the-badge&logo=githubactions&logoColor=white&label=Editor%20ARM64" alt="Editor ARM64 Build Status" /></a>
  <a href="https://github.com/dawalishi821/MirageMobile/"><img src="https://img.shields.io/badge/Android-Mirage%20Mobile-3DDC84?style=for-the-badge&logo=android&logoColor=white" alt="Mirage Mobile for Android" /></a>
  <img src="https://img.shields.io/badge/QQ%20%E4%BA%A4%E6%B5%81%E7%BE%A4-2160040437-12B7F5?style=for-the-badge&logo=tencentqq&logoColor=white" alt="QQ 交流群 2160040437" />
  <a href="LICENSE"><img src="https://img.shields.io/github/license/laobamac/MirageWallpaper?style=for-the-badge&color=0EA5E9" alt="GPL-3.0 License" /></a>
</p>

<p align="center">
  <a href="https://trendshift.io/repositories/119636?utm_source=trendshift-badge&amp;utm_medium=badge&amp;utm_campaign=badge-trendshift-119636" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/trendshift/repositories/119636/daily?language=C%2B%2B" alt="laobamac%2FMirageWallpaper | Trendshift" width="250" height="55" /></a>
</p>

<br />

<img src="website/public/images/product/rendered-scene.webp" width="960" alt="Mirage 在 macOS 桌面实时渲染场景壁纸" />

<sub>Mirage 在 macOS 桌面原生实时渲染高帧率交互式场景壁纸</sub>

</div>

---

## ✨ 为什么选择 Mirage

Mirage 不是套壳播放器，而是从渲染底层到桌面体验**全链路原生重构**的 macOS 动态壁纸平台：三个独立隔离的原生渲染进程分别驱动场景、视频与网页壁纸，结合系统级屏保、双方案动态锁屏、内置 Steam 创意工坊、配套壁纸编辑器（**Mirage Editor**）与配套安卓客户端（**Mirage Mobile**），将完整的动态壁纸工作流带入 Apple 生态。

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>🎬 三大独立原生渲染引擎</h3>
      <p><b>SceneRenderer</b>（Vulkan / Metal + MetalFX + QuickJS）、<b>VideoRenderer</b>（AVFoundation + VideoToolbox + 定制 FFmpeg 8.1.2 + dav1d）与 <b>WebRenderer</b>（零外部依赖原生 WKWebView）彼此独立运行，低占用、高稳定、不拖累主界面。</p>
    </td>
    <td width="50%" valign="top">
      <h3>🔒 系统屏保与双方案动态锁屏</h3>
      <p>独立 <code>MirageScreenSaver.saver</code> 支持场景、网页与视频且无需主程序常驻；内置「自动跟随桌面」同步，并提供 <b>macOS 26+ 系统壁纸扩展（方案 A）</b> 与 <b>macOS 14.2+ 锁屏槽位接管（方案 B）</b> 两套动态锁屏能力。</p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🌐 发现流与内置创意工坊</h3>
      <p>内置基于 <b>.NET 10 + SteamKit2</b> 的独立 Steam 服务，支持登录鉴权、发现页推荐、创意工坊搜索筛选、已订阅管理与分块断点下载；同时无缝识别本地 <code>431960</code> 工坊目录与自定义导入目录。</p>
    </td>
    <td width="50%" valign="top">
      <h3>🎨 Mirage Editor 配套壁纸编辑器</h3>
      <p>面向 macOS 深度适配的配套壁纸编辑器，按需独立拉取运行时不膨胀主程序体积。在 Apple Silicon 上通过原生 <b>ARM64 Wine + FEX + DXVK + MoltenVK + D3D11MetalInterop</b> 直出 Metal 共享纹理。</p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>📱 配套安卓端与跨设备互传</h3>
      <p>通过 <b>Mirage Sync v2</b> 局域网加密协议，与官方配套安卓客户端 <a href="https://github.com/dawalishi821/MirageMobile/"><b>Mirage Mobile</b></a> 及其他 Mac 双向互传原版场景/网页/视频壁纸；同时原生兼容 Wallpaper Engine Android <code>.mpkg</code> 无线转换导出。</p>
    </td>
    <td width="50%" valign="top">
      <h3>⚡ 极致节能与 4K 离线烘焙</h3>
      <p>支持 MetalFX 超分、MSAA ×2/×4/×8、10–120 FPS 与细粒度播放规则（窗口覆盖率阈值、全屏、播音、休眠、电池策略）；内置离线烘焙引擎，可将任意壁纸批量导出为最高 4K 60fps 视频壁纸。</p>
    </td>
  </tr>
</table>

---

## 🚀 三大原生渲染引擎

每个壁纸类型均由独立的原生渲染器进程承载，故障隔离、内存可控，并共用统一的控制通道与布局规范：

| 渲染引擎 | 核心技术栈 | 硬件加速与画质 | 交互与音频能力 | 独立产物工具 |
| :--- | :--- | :--- | :--- | :--- |
| **SceneRenderer** | C++20 Modules · Vulkan · MoltenVK · VMA · Metal · MSL · QuickJS · glslang · SPIRV-Reflect · SPIRV-Cross · Eigen | **MetalFX** 超分 · MSAA (×2/×4/×8) · 50%/75%/原生分辨率缩放 · 10–120 FPS | 场景脚本引擎 · 实时属性调节 · Core Audio (`wavsen`) 音频响应 | `SceneWallpaper` · `SceneWallpaperMetal` · `SceneBaker` · `SceneBakerMetal` · `SceneViewer` |
| **VideoRenderer** | C++20 / ObjC++ · AVFoundation · 定制纯解码器 FFmpeg 8.1.2 · `dav1d` | **VideoToolbox** 全系硬解（H.264 / HEVC / VP9 / AV1 / MPEG-2 / MPEG-4 / ProRes）+ 自动转码回退 | 磁盘/内存双加载模式 · 填充/位置/色彩调节 · 无缝循环播放 | `VideoWallpaper` · `VideoBaker` · `VideoViewer` |
| **WebRenderer** | C++20 / ObjC++ · 原生 **WKWebView**（无重型 CEF 负担，零第三方依赖） | 原生 WebKit GPU 合成 · 高 DPI 清晰渲染 · 网页信任安全机制 | 桌面鼠标输入透传 · Live2D 兼容层 · Core Audio + vDSP 64 频段实时频谱 · NowPlaying 媒体信息桥接 | `WebWallpaper` · `WebScreenSaver` · `WebBaker` · `WebViewer` |

场景壁纸默认使用 **Vulkan**，通过应用自带的 MoltenVK 兼容已有场景。要试用 **原生 Metal**，请在 **设置 → 性能 → 渲染质量 → 场景壁纸渲染后端** 中选择 Metal，点按“好”后当前场景会重新加载。Metal 可降低部分场景的 CPU 和内存占用。首次安装或更新后若选择“继续使用 Vulkan”，以后不会再收到切换提示，仍可在设置中手动切换。

桌面、预览、屏保、动态锁屏和新建的烘焙任务共用此选择。网页和普通视频壁纸不受影响。Vulkan 使用 `libMirageSceneSaver.dylib`，原生 Metal 使用 `libMirageSceneMetal.dylib`。两者采用场景运行时 ABI 2，网页运行时保持 ABI 1。

---

## 🧩 配套生态：编辑器与安卓客户端

<a id="mirage-editor"></a>

### 🎨 Mirage Editor（`StandaloneEditor`）

<table>
  <tr>
    <td width="96" align="center" valign="middle">
      <img src="StandaloneEditor/assets/MirageEditor.png" width="76" height="76" alt="Mirage Editor Icon" />
    </td>
    <td valign="middle">
      <b>专为 macOS 深度适配的配套壁纸编辑器</b><br />
      在 Mirage 设置中一键安装、修复与管理，支持直接创作和编辑场景、网页与视频壁纸，无缝融入 macOS 体验。
    </td>
  </tr>
</table>

- **按需独立分发**：编辑器运行环境按需下载并独立签名公证，主程序 `Mirage.app` 始终保持轻量化（CI 严控包体小于 110 MB）。
- **Apple Silicon 原生管线（`arm64`）**：基于固定开源版本构建的原生 **ARM64 Wine + FEX** 组合，结合 **DXVK + MoltenVK** 与自研 **`D3D11MetalInterop`** 跨进程共享 GPU 纹理直出 Metal，配合 `ShaderOptimizer`、`NativeCompositor`、`NativeBridge` 原生项目选择器与系统音频桥接。
- **Intel 原生支持（`x86_64`）**：独立构建、签名与公证的 Intel 架构运行环境。
- **正版资格校验与安全启动**：启动前通过内置 Steam 服务自动核验 Wallpaper Engine 正版所有权，并采用一次性票据（`--launch-ticket`）与单实例窗口激活机制。

> [!IMPORTANT]
> **Mirage Editor** 启动与内容拉取需要登录拥有 Wallpaper Engine 正版授权的 Steam 账号。

<a id="mirage-mobile"></a>

### 📱 配套安卓客户端（Mirage Mobile）与跨端互传

Mirage 提供两套原生跨设备无线互联方案，满足不同移动端使用习惯：

| 互联方案 | 适配端 | 协议与安全机制 | 支持能力 |
| :--- | :--- | :--- | :--- |
| **Mirage 互传（Mirage Sync v2）** | [**Mirage Mobile（官方配套安卓端）**](https://github.com/dawalishi821/MirageMobile/) 及其他 macOS Mirage 设备 | `MRGSYNC1` 协议 · Bonjour (`_mirage-sync._tcp`) 自动发现 · **SPAKE2 / ECDH-P256** 密钥交换 · **AES-GCM** 加密传输 · 6 位 PIN / 二维码配对 | **双向原版无损互传** `scene` / `web` / `video` 壁纸 · 信任设备持久化 · 断点续传 · 冲突策略控制 |
| **Wallpaper Engine Android 兼容** | Wallpaper Engine Android（Android 10+） | 原生兼容官方组播发现与 PIN 配对协议 | 内置纯 C++20 **`SceneMobileConverter`**（着色器重写 + 纹理转码）与预渲染烘焙，生成 `.mpkg` 无线直传或批量导出 |

---

## 🏗️ 系统架构

```mermaid
flowchart LR
    subgraph UI["Mirage.app (SwiftUI 控制面)"]
        Lib["已安装库 / 发现 / 创意工坊 / 已订阅"]
        Ctrl["多显示器控制 / 播放列表 / 智能节能 / 烘焙队列"]
    end

    subgraph Renderers["独立渲染与烘焙进程"]
        Scene["SceneWallpaper & SceneBaker (Vulkan / Metal + MetalFX)"]
        Video["VideoWallpaper & VideoBaker (AVFoundation + FFmpeg 8.1.2)"]
        Web["WebWallpaper & WebBaker (Native WKWebView + Core Audio FFT)"]
    end

    subgraph System["macOS 系统集成"]
        Saver["MirageScreenSaver.saver (独立屏保 / 动态锁屏方案 B)"]
        Ext["MirageWallpaperExtension.appex (动态锁屏方案 A, macOS 26+)"]
        Login["Mirage Login Item (开机自启)"]
    end

    subgraph Ecosystem["服务与配套生态"]
        Steam["MirageSteamService (.NET 10 + SteamKit2)"]
        Editor["Mirage Editor.app (ARM64 Wine+FEX / x86_64 + D3D11MetalInterop)"]
        Mobile["Mirage Mobile (Android) & 局域网 Mac (Mirage Sync v2)"]
        WEAndroid["Wallpaper Engine Android (.mpkg / SceneMobileConverter)"]
    end

    UI -->|控制通道| Renderers
    UI -->|配置同步 / XPC| System
    UI -->|JSON IPC| Steam
    UI -->|按需运行时 & 票据启动| Editor
    Steam -->|所有权校验 & 内容拉取| Editor
    UI -->|Bonjour + SPAKE2 + AES-GCM| Mobile
    UI -->|原生配对 + C++20 转码| WEAndroid
```

---

## 🎛️ 桌面体验与智能节能

- **多显示器与刘海屏适配**：为每块外接/内置显示器独立指定壁纸、播放列表与启停状态；内置 MacBook 刘海区域顶部遮罩（`DesktopWallpaperNotchMask`），与系统菜单栏自然融合。
- **播放列表与实时自定义**：支持按顺序/随机切换、定时与过渡效果配置；支持实时修改壁纸用户属性、色彩偏移、填充位置与预设，并自动同步至屏保与动态锁屏。
- **细粒度播放与节能规则**：
  - **其他应用获焦 / 播放音频**：保持运行、静音或暂停。
  - **窗口覆盖率检测**：可自定义 1%–100% 屏幕遮挡阈值，超过即自动暂停渲染。
  - **其他应用全屏 / 显示器休眠 / 笔记本电池模式**：保持运行、暂停或**彻底停止并释放内存**。
  - **多语言原生界面**：完整支持简体中文、繁体中文与 English。

> [!NOTE]
> **动态锁屏说明**：**方案 A**（macOS 26+）基于逆向系统壁纸扩展接口实现，可能随未来 macOS 更新变动；**方案 B**（macOS 14.2+）通过 Mirage 屏保组件在锁屏时临时接管系统墙纸槽位并在解锁后自动恢复。两者均支持场景、网页与视频壁纸，并可开启「跟随桌面」自动同步。

---

## 📦 下载与安装

Mirage 官方发行版提供 **Apple Silicon (`arm64`)** 与 **Intel (`x86_64`)** 双架构原生压缩包，均经 **Apple Developer ID 签名与公证（Notarized & Stapled）**，并内置 **Sparkle EdDSA 签名自动更新**（支持 Stable 稳定版与 Beta 预览版通道）。

| 项目 | 要求 |
| :--- | :--- |
| **操作系统** | macOS 14.2 Sonoma 及以上（动态锁屏方案 A 需 macOS 26 及以上） |
| **处理器架构** | Apple Silicon (`arm64`) 或 Intel (`x86_64`) |
| **下载渠道** | [GitHub Releases](https://github.com/laobamac/MirageWallpaper/releases) · [官方网站 mirage.simplehac.cn](https://mirage.simplehac.cn) |
| **配套安卓端** | [dawalishi821/MirageMobile](https://github.com/dawalishi821/MirageMobile/) |

1. 前往 [Releases](https://github.com/laobamac/MirageWallpaper/releases) 下载对应架构的 `Mirage-*-macOS-arm64.zip`（Apple Silicon）或 `Mirage-*-macOS-x86_64.zip`（Intel）。
2. 解压并将 `Mirage.app` 拖入 `/Applications`（应用程序）目录即可启动。
3. 首次打开后，可直接导入本地壁纸、关联已有 Steam 创意工坊目录（`431960`），或登录 Steam 账号在内置创意工坊中浏览与下载。

---

## 🛠️ 从源码构建

<details>
<summary><b>展开查看完整本地编译步骤与依赖清单</b></summary>

### 前置依赖

- **Xcode**（包含 **macOS 26 SDK**，用于链接当前系统 UI 与壁纸扩展）
- **CMake ≥ 4.3.1**（`SceneRenderer` 使用 C++20 Modules + Clang 22，CMake 4.3.0 及以下版本不被支持）
- **.NET 10 SDK**（用于构建自包含单文件 `MirageSteamService`）
- **Homebrew 构建工具链与库**：

```bash
brew install cmake ninja pkg-config llvm@22 freetype fontconfig ffmpeg dav1d nasm vulkan-headers
```

### 一键构建

```bash
# 1. 克隆仓库
git clone https://github.com/laobamac/MirageWallpaper.git
cd MirageWallpaper

# 2. 构建定制纯解码器 FFmpeg 8.1.2（启用 VideoToolbox 与 dav1d）
./scripts/build_ffmpeg.sh

# 3. 依次构建三大渲染器与 Mirage.app（默认 Release）
LLVM_FORMULA=llvm@22 ./scripts/build_all.sh
```

构建完成后，完整应用包位于 `Mirage/dist/Mirage.app`。

### 常用构建参数与环境变量

| 命令 / 变量 | 说明 |
| :--- | :--- |
| `./scripts/build_all.sh debug` | 构建 Debug 版本 |
| `./scripts/build_all.sh renderers` | 仅编译 `SceneRenderer` / `WebRenderer` / `VideoRenderer` |
| `./scripts/build_all.sh scene \| web \| video` | 单独编译指定渲染器 |
| `./scripts/build_all.sh app` | 仅编译并打包 `Mirage.app`（假定渲染器已就绪） |
| `./scripts/build_all.sh clean` | 清理所有子项目构建目录与产物 |
| `JOBS=N` | 指定并行编译线程数（默认使用全部逻辑核心） |
| `MIRAGE_ARCH=arm64\|x86_64` | 指定目标架构（默认为当前宿主机架构） |
| `MIRAGE_STEAM_WEB_API_KEY=<32位HEX>` | 可选，内置 Steam Web API Key（不提供亦可正常构建，可在应用设置中填写） |
| `SCENERENDERER_BINARY_ARCHIVE=1` | 可选，在场景进程中启用 Metal 二进制管线归档，默认关闭。性能取决于设备和驱动。 |

</details>

---

## 🗂️ 仓库结构

| 目录 | 说明 |
| :--- | :--- |
| [`Mirage/`](Mirage) | macOS 主程序（SwiftUI）、屏保组件（`MirageScreenSaver`）、动态锁屏扩展（`MirageWallpaperExtension`）、开机登录项与原生移动场景转换器 |
| [`SceneRenderer/`](SceneRenderer) | C++20 场景壁纸渲染引擎（Vulkan / MoltenVK / Metal / QuickJS / Core Audio）及烘焙、屏保与预览工具 |
| [`VideoRenderer/`](VideoRenderer) | C++20 / ObjC++ 视频壁纸渲染引擎（AVFoundation / VideoToolbox / FFmpeg）及烘焙与预览工具 |
| [`WebRenderer/`](WebRenderer) | 零外部依赖原生 `WKWebView` 网页壁纸渲染引擎、音频频谱捕获与 Live2D 兼容层 |
| [`StandaloneEditor/`](StandaloneEditor) | 配套壁纸编辑器（`Mirage Editor.app`）适配源码、Metal 纹理互操作层、原生桥接与运行时打包工具 |
| [`SteamService/`](SteamService) | 基于 .NET 10 与 SteamKit2 的独立 Steam 登录、创意工坊下载与编辑器所有权校验服务 |
| [`scripts/`](scripts) | 顶层一键构建脚本与 FFmpeg 纯解码器构建脚本 |
| [`website/`](website) | Mirage 官方网站（Astro）源码 |
| [`LinuxUI/`](LinuxUI) | 独立的 Qt6 / QML 实验性 Linux 界面工程 |

---

## 🤝 开发团队、致谢与支持

### 核心团队

| 开发者 | 角色 | GitHub |
| :--- | :--- | :--- |
| **Xiaoci Wang** | 项目作者 · 核心开发者 | [@laobamac](https://github.com/laobamac) |
| **Jiale Yu** | 核心开发者 · Mirage Mobile 作者 | [@dawalishi821](https://github.com/dawalishi821) |
| **Pikachu Ren** | 开发者 | [@PIKACHUIM](https://github.com/PIKACHUIM) |
| **Yinan Qin** | 开发者 | [@elysia-best](https://github.com/elysia-best) |

### 开源致谢

Mirage 的实现离不开众多优秀开源项目的支持，在此一并致谢：
[MoltenVK](https://github.com/KhronosGroup/MoltenVK) · [FFmpeg](https://ffmpeg.org/) · [dav1d](https://code.videolan.org/videolan/dav1d) · [QuickJS](https://bellard.org/quickjs/) · [glslang](https://github.com/KhronosGroup/glslang) · [SPIRV-Reflect](https://github.com/KhronosGroup/SPIRV-Reflect) · [VulkanMemoryAllocator](https://github.com/GPUOpen-LibrariesAndSDKs/VulkanMemoryAllocator) · [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross) · [bcdec](https://github.com/iOrange/bcdec) · [Eigen](https://eigen.tuxfamily.org/) · [SteamKit2](https://github.com/SteamRE/SteamKit) · [DepotDownloader](https://github.com/SteamRE/DepotDownloader) · [Sparkle](https://sparkle-project.org/) · [Wine](https://www.winehq.org/) · [FEX](https://github.com/FEX-Emu/FEX) · [DXVK](https://github.com/doitsujin/dxvk)

### 💬 社区与反馈

- **提交问题与建议**：[GitHub Issues](https://github.com/laobamac/MirageWallpaper/issues/new/choose)
- **QQ 交流群**：`2160040437`

### 💖 支持 Mirage

Mirage 将持续保持免费与开源开发。如果它为你的桌面带来了愉悦与效率，欢迎按意愿赞助支持持续维护与兼容性改进：

- **爱发电**：[ifdian.net/a/laobamac](https://www.ifdian.net/a/laobamac)
- **USDT**：`0xFc0a5C52e3A085FEc7b077FE3D2C413114Bf880D`

<details>
<summary><b>展开查看微信支付 / 支付宝 / 爱发电赞助二维码</b></summary>

<br />

<div align="center">
  <table>
    <tr>
      <td align="center"><img src="website/public/images/support/afdian.jpg" width="160" alt="爱发电" /><br /><sub><b>爱发电</b></sub></td>
      <td align="center"><img src="website/public/images/support/wechat-pay.png" width="160" alt="微信支付" /><br /><sub><b>微信支付</b></sub></td>
      <td align="center"><img src="website/public/images/support/alipay.jpg" width="160" alt="支付宝" /><br /><sub><b>支付宝</b></sub></td>
    </tr>
  </table>
</div>

</details>

---

## 📄 开源协议

本项目基于 **[GNU General Public License v3.0 (GPL-3.0)](LICENSE)** 协议开源。第三方组件许可证详见各子目录 `Licenses/` 文件夹。

<div align="center">
  <sub>Copyright © 2026 王孝慈. All rights reserved.</sub>
</div>
