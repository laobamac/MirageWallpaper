<div align="center">

<img src="Mirage/Mirage%20Wallpaper/Resources/Assets.xcassets/AppIcon.appiconset/icon_512.png" width="120" height="120" alt="Mirage Icon" />

# Mirage

**Next-Generation Native Live Wallpaper Engine & Ecosystem for macOS**

*Scene · Web · Video · Screen Saver & Dynamic Lock Screen · Companion Editor · Android Sync*

<p>
  <a href="README.md">简体中文</a> &nbsp;·&nbsp;
  <strong>English</strong>
</p>

<p>
  <a href="https://mirage.simplehac.cn">Website</a> &nbsp;·&nbsp;
  <a href="https://github.com/laobamac/MirageWallpaper/releases">Releases</a> &nbsp;·&nbsp;
  <a href="#mirage-editor">Mirage Editor</a> &nbsp;·&nbsp;
  <a href="#mirage-mobile">Mirage Mobile (Android)</a> &nbsp;·&nbsp;
  <a href="https://github.com/laobamac/MirageWallpaper/issues/new/choose">Issues</a>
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
  <img src="https://img.shields.io/badge/QQ%20Group-2160040437-12B7F5?style=for-the-badge&logo=tencentqq&logoColor=white" alt="QQ Group 2160040437" />
  <a href="LICENSE"><img src="https://img.shields.io/github/license/laobamac/MirageWallpaper?style=for-the-badge&color=0EA5E9" alt="GPL-3.0 License" /></a>
</p>

<p align="center">
  <a href="https://trendshift.io/repositories/119636?utm_source=trendshift-badge&amp;utm_medium=badge&amp;utm_campaign=badge-trendshift-119636" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/trendshift/repositories/119636/daily?language=C%2B%2B" alt="laobamac%2FMirageWallpaper | Trendshift" width="250" height="55" /></a>
</p>

<br />

<img src="website/public/images/product/rendered-scene.webp" width="960" alt="Mirage rendering a live interactive scene wallpaper on macOS" />

<sub>Mirage rendering a high-framerate interactive scene wallpaper natively on macOS</sub>

</div>

---

## ✨ Why Mirage

Mirage is not a wrapper or web-shell player—it is a **ground-up native macOS live wallpaper platform**. Three isolated native renderer processes power Scene, Video, and Web wallpapers independently, paired with a standalone Screen Saver, dual-mode Dynamic Lock Screen, built-in Steam Workshop integration, the adapted **Mirage Editor**, and the companion Android client **Mirage Mobile**.

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>🎬 Three Isolated Native Renderers</h3>
      <p><b>SceneRenderer</b> (Vulkan / Metal + MetalFX + QuickJS), <b>VideoRenderer</b> (AVFoundation + VideoToolbox + custom FFmpeg 8.1.2 + dav1d), and <b>WebRenderer</b> (zero-dependency native WKWebView) run in isolated processes for low overhead and rock-solid stability.</p>
    </td>
    <td width="50%" valign="top">
      <h3>🔒 Screen Saver & Dual Dynamic Lock Screen</h3>
      <p>Standalone <code>MirageScreenSaver.saver</code> renders Scene, Web, and Video wallpapers even when the main app is closed. Includes automatic desktop sync plus two Dynamic Lock Screen modes: <b>Scheme A (macOS 26+ WallpaperExtension)</b> and <b>Scheme B (macOS 14.2+ lock-slot takeover)</b>.</p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🌐 Discover Feed & Built-in Workshop</h3>
      <p>Powered by a dedicated <b>.NET 10 + SteamKit2</b> background service supporting Steam sign-in, curated discovery, Workshop search/filtering, subscriptions, and resumable chunked downloads—alongside direct support for existing local <code>431960</code> libraries and imported folders.</p>
    </td>
    <td width="50%" valign="top">
      <h3>🎨 Mirage Editor (Companion Authoring)</h3>
      <p>A deeply adapted macOS wallpaper editor with an on-demand runtime that keeps the main app slim. On Apple Silicon, native <b>ARM64 Wine + FEX + DXVK + MoltenVK + D3D11MetalInterop</b> shares GPU textures straight into Metal.</p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>📱 Companion Android App & Encrypted Sync</h3>
      <p>Transfer original Scene, Web, and Video wallpapers bidirectionally with the official Android companion <a href="https://github.com/dawalishi821/MirageMobile/"><b>Mirage Mobile</b></a> and other Macs over <b>Mirage Sync v2</b>, or export <code>.mpkg</code> packages wirelessly to Wallpaper Engine Android.</p>
    </td>
    <td width="50%" valign="top">
      <h3>⚡ Power Intelligence & 4K Offline Baking</h3>
      <p>Fine-grained playback rules (window coverage threshold, fullscreen, audio playback, display sleep, battery mode), MetalFX upscaling, MSAA ×2/×4/×8, 10–120 FPS control, and a batch offline baker outputting up to 4K 60fps video wallpapers.</p>
    </td>
  </tr>
</table>

---

## 🚀 Native Rendering Engines

Each wallpaper format runs inside a dedicated native process with fault isolation, unified layout/color adjustments, and purpose-built tooling:

| Engine | Core Stack | Hardware Acceleration & Visuals | Interactive & Audio Features | Companion Tools |
| :--- | :--- | :--- | :--- | :--- |
| **SceneRenderer** | C++20 Modules · Vulkan · MoltenVK · VMA · Metal · MSL · QuickJS · glslang · SPIRV-Reflect · SPIRV-Cross · Eigen | **MetalFX** upscaling · MSAA (×2/×4/×8) · 50% / 75% / Native resolution scale · 10–120 FPS | Scene script runtime · live property editing · Core Audio (`wavsen`) audio reactivity | `SceneWallpaper` · `SceneWallpaperMetal` · `SceneBaker` · `SceneBakerMetal` · `SceneViewer` |
| **VideoRenderer** | C++20 / ObjC++ · AVFoundation · Custom decoder-only FFmpeg 8.1.2 · `dav1d` | **VideoToolbox** decode (H.264 / HEVC / VP9 / AV1 / MPEG-2 / MPEG-4 / ProRes) + automatic transcode fallback | Disk or memory loading · fill/position/color controls · seamless looping | `VideoWallpaper` · `VideoBaker` · `VideoViewer` |
| **WebRenderer** | C++20 / ObjC++ · Native **WKWebView** (no heavy CEF, zero third-party deps) | Native WebKit GPU compositing · crisp HiDPI output · persistent web trust guard | Desktop pointer forwarding · Live2D compatibility layer · Core Audio + vDSP 64-band FFT spectrum · NowPlaying media bridge | `WebWallpaper` · `WebScreenSaver` · `WebBaker` · `WebViewer` |

Scene wallpapers default to **Vulkan** through the bundled MoltenVK library for compatibility with existing scenes. To try **native Metal**, open **Settings → Performance → Rendering quality → Scene wallpaper renderer**, choose Metal and click **OK** to reload active scenes. Metal can reduce CPU and memory usage in some scenes. If Mirage suggests switching after installation or an update, choosing **Keep Vulkan** dismisses future prompts. You can still switch in Settings.

The selection applies to the desktop, previews, screen savers, the dynamic lock screen and new baking jobs. Web and regular video wallpapers are unaffected. Vulkan uses `libMirageSceneSaver.dylib` and native Metal uses `libMirageSceneMetal.dylib`. Both use scene runtime ABI 2. The web runtime remains at ABI 1.

---

## 🧩 Companion Ecosystem: Editor & Android

<a id="mirage-editor"></a>

### 🎨 Mirage Editor (`StandaloneEditor`)

<table>
  <tr>
    <td width="96" align="center" valign="middle">
      <img src="StandaloneEditor/assets/MirageEditor.png" width="76" height="76" alt="Mirage Editor Icon" />
    </td>
    <td valign="middle">
      <b>Deeply Adapted Wallpaper Editor for macOS</b><br />
      Install, repair, or manage directly from Mirage Settings to create and customize Scene, Web, and Video wallpapers with native macOS integration.
    </td>
  </tr>
</table>

- **On-Demand Runtime Delivery**: The editor runtime is signed, notarized, and downloaded separately on demand, keeping `Mirage.app` lightweight (CI enforces a < 110 MB app bundle ceiling).
- **Native Apple Silicon Pipeline (`arm64`)**: Built from pinned open-source **ARM64 Wine + FEX**, paired with **DXVK + MoltenVK** and Mirage's **`D3D11MetalInterop`** for shared GPU textures straight to Metal, alongside `ShaderOptimizer`, `NativeCompositor`, a native macOS `ProjectPicker` bridge, and system audio routing.
- **Native Intel Support (`x86_64`)**: Dedicated signed and notarized Intel runtime package.
- **Ownership Verification & Safe Launch**: Verifies Wallpaper Engine ownership via the embedded Steam service prior to launch, guarded by single-use launch tickets (`--launch-ticket`) and single-instance window activation.

> [!IMPORTANT]
> Launching **Mirage Editor** and retrieving editor assets requires signing in with a Steam account that owns a legitimate copy of Wallpaper Engine.

<a id="mirage-mobile"></a>

### 📱 Companion Android Client (Mirage Mobile) & Cross-Device Sync

Mirage ships two native wireless transfer pipelines to cover both the Mirage ecosystem and existing Android setups:

| Pipeline | Target Client | Protocol & Security | Capabilities |
| :--- | :--- | :--- | :--- |
| **Mirage Sync v2** | [**Mirage Mobile (Official Android App)**](https://github.com/dawalishi821/MirageMobile/) & peer macOS Mirage devices | `MRGSYNC1` · Bonjour (`_mirage-sync._tcp`) discovery · **SPAKE2 / ECDH-P256** key exchange · **AES-GCM** encrypted frames · 6-digit PIN / QR pairing | **Bidirectional lossless transfer** of original `scene`, `web`, and `video` wallpapers · persistent trust store · resumable transfers · conflict policies |
| **Wallpaper Engine Android** | Wallpaper Engine Android (Android 10+) | Native multicast discovery & PIN pairing compatibility | Built-in C++20 **`SceneMobileConverter`** (shader rewriting & texture transcoding) and pre-rendered video export into `.mpkg` packages |

---

## 🏗️ Architecture

```mermaid
flowchart LR
    subgraph UI["Mirage.app (SwiftUI Control Plane)"]
        Lib["Library / Discover / Workshop / Subscriptions"]
        Ctrl["Multi-Display / Playlists / Power Rules / Bake Queue"]
    end

    subgraph Renderers["Isolated Renderers & Offline Bakers"]
        Scene["SceneWallpaper & SceneBaker (Vulkan / Metal + MetalFX)"]
        Video["VideoWallpaper & VideoBaker (AVFoundation + FFmpeg 8.1.2)"]
        Web["WebWallpaper & WebBaker (Native WKWebView + Core Audio FFT)"]
    end

    subgraph System["macOS System Integration"]
        Saver["MirageScreenSaver.saver (Standalone Saver / Lock Scheme B)"]
        Ext["MirageWallpaperExtension.appex (Lock Scheme A, macOS 26+)"]
        Login["Mirage Login Item (Launch at Login)"]
    end

    subgraph Ecosystem["Services & Companion Ecosystem"]
        Steam["MirageSteamService (.NET 10 + SteamKit2)"]
        Editor["Mirage Editor.app (ARM64 Wine+FEX / x86_64 + D3D11MetalInterop)"]
        Mobile["Mirage Mobile (Android) & Peer Macs (Mirage Sync v2)"]
        WEAndroid["Wallpaper Engine Android (.mpkg / SceneMobileConverter)"]
    end

    UI -->|Control Channel| Renderers
    UI -->|Config Sync / XPC| System
    UI -->|JSON IPC| Steam
    UI -->|On-Demand Runtime & Ticket| Editor
    Steam -->|Ownership & Assets| Editor
    UI -->|Bonjour + SPAKE2 + AES-GCM| Mobile
    UI -->|Native Pairing + C++20 Converter| WEAndroid
```

---

## 🎛️ Desktop Polish & Power Intelligence

- **Multi-Display & Notch Support**: Independent wallpaper selection, playlists, and stop controls per connected display; built-in MacBook notch mask (`DesktopWallpaperNotchMask`) for clean menu bar blending.
- **Playlists & Live Customization**: Ordered/shuffled playback with schedule and transition controls; real-time user properties, color adjustments, and fill/position presets automatically synced to Screen Saver and Dynamic Lock Screen.
- **Granular Power & Playback Rules**:
  - **Other app focused / playing audio**: Keep running, mute, or pause.
  - **Window coverage pause**: Configurable 1%–100% screen coverage threshold to automatically pause rendering when occluded.
  - **Fullscreen app / display asleep / laptop on battery**: Keep running, pause, or **stop & free memory**.
  - **Localized Interface**: Native Simplified Chinese, Traditional Chinese, and English UI.

> [!NOTE]
> **Dynamic Lock Screen**: **Scheme A** (macOS 26+) uses reverse-engineered system wallpaper extension APIs and may be affected by future macOS updates; **Scheme B** (macOS 14.2+) temporarily takes over the system wallpaper slot while locked using Mirage's screen saver module and restores your desktop on unlock. Both support Scene, Web, and Video wallpapers with optional desktop-follow sync.

---

## 📦 Download & Installation

Official releases ship native **Apple Silicon (`arm64`)** and **Intel (`x86_64`)** archives—**Apple Developer ID signed, notarized, and stapled**—with **Sparkle EdDSA-signed auto-updates** across Stable and Beta channels.

| Item | Requirement |
| :--- | :--- |
| **Operating System** | macOS 14.2 Sonoma or newer (macOS 26+ required for Dynamic Lock Screen Scheme A) |
| **Architecture** | Apple Silicon (`arm64`) or Intel (`x86_64`) |
| **Downloads** | [GitHub Releases](https://github.com/laobamac/MirageWallpaper/releases) · [mirage.simplehac.cn](https://mirage.simplehac.cn) |
| **Android Companion** | [dawalishi821/MirageMobile](https://github.com/dawalishi821/MirageMobile/) |

1. Download `Mirage-*-macOS-arm64.zip` (Apple Silicon) or `Mirage-*-macOS-x86_64.zip` (Intel) from [Releases](https://github.com/laobamac/MirageWallpaper/releases).
2. Extract and move `Mirage.app` into `/Applications`.
3. Import local wallpapers, point Mirage to an existing Steam Workshop folder (`431960`), or sign in with Steam to browse and download directly from the built-in Workshop.

---

## 🛠️ Build from Source

<details>
<summary><b>Expand prerequisites and local build commands</b></summary>

### Prerequisites

- **Xcode** with the **macOS 26 SDK**
- **CMake ≥ 4.3.1** (required for `SceneRenderer` C++20 module BMI generation with Clang 22)
- **.NET 10 SDK** (for publishing the self-contained `MirageSteamService` binary)
- **Homebrew dependencies**:

```bash
brew install cmake ninja pkg-config llvm@22 freetype fontconfig ffmpeg dav1d nasm vulkan-headers
```

### Build Steps

```bash
# 1. Clone the repository
git clone https://github.com/laobamac/MirageWallpaper.git
cd MirageWallpaper

# 2. Build the custom decoder-only FFmpeg 8.1.2 (VideoToolbox + dav1d)
./scripts/build_ffmpeg.sh

# 3. Build all three renderers and Mirage.app (Release by default)
LLVM_FORMULA=llvm@22 ./scripts/build_all.sh
```

The assembled app bundle is output to `Mirage/dist/Mirage.app`.

### Useful Targets & Environment Variables

| Target / Variable | Description |
| :--- | :--- |
| `./scripts/build_all.sh debug` | Debug build |
| `./scripts/build_all.sh renderers` | Build only `SceneRenderer`, `WebRenderer`, and `VideoRenderer` |
| `./scripts/build_all.sh scene \| web \| video` | Build a single renderer |
| `./scripts/build_all.sh app` | Build and bundle `Mirage.app` (assumes renderers are built) |
| `./scripts/build_all.sh clean` | Clean all sub-project build directories and outputs |
| `JOBS=N` | Override parallel build jobs (defaults to logical CPU count) |
| `MIRAGE_ARCH=arm64\|x86_64` | Target architecture (defaults to current host architecture) |
| `MIRAGE_STEAM_WEB_API_KEY=<32-hex>` | Optional built-in Steam Web API Key (can also be configured in-app) |
| `SCENERENDERER_BINARY_ARCHIVE=1` | Optionally enable Metal binary pipeline archives in the scene process. Off by default. Performance depends on the device and driver. |

</details>

---

## 🗂️ Repository Layout

| Directory | Description |
| :--- | :--- |
| [`Mirage/`](Mirage) | Main macOS SwiftUI app, `MirageScreenSaver`, `MirageWallpaperExtension`, Login Item, and native C++20 `SceneMobileConverter` |
| [`SceneRenderer/`](SceneRenderer) | C++20 Scene wallpaper engine (Vulkan / MoltenVK / Metal / QuickJS / Core Audio) with Baker, ScreenSaver, and Viewer tools |
| [`VideoRenderer/`](VideoRenderer) | C++20 / ObjC++ Video wallpaper engine (AVFoundation / VideoToolbox / FFmpeg) with Baker and Viewer tools |
| [`WebRenderer/`](WebRenderer) | Zero-dependency native `WKWebView` Web wallpaper engine, Core Audio FFT spectrum capture, and Live2D compatibility layer |
| [`StandaloneEditor/`](StandaloneEditor) | Companion `Mirage Editor.app` adaptation sources, `D3D11MetalInterop`, native bridge, and runtime packaging tools |
| [`SteamService/`](SteamService) | Dedicated .NET 10 + SteamKit2 service for authentication, Workshop downloads, and editor ownership checks |
| [`scripts/`](scripts) | Top-level build orchestration and decoder-only FFmpeg build scripts |
| [`website/`](website) | Official Mirage website (Astro) |
| [`LinuxUI/`](LinuxUI) | Separate experimental Qt6 / QML Linux frontend |

---

## 🤝 Team, Credits & Sponsorship

### Core Team

| Developer | Role | GitHub |
| :--- | :--- | :--- |
| **Xiaoci Wang** | Creator · Core Developer | [@laobamac](https://github.com/laobamac) |
| **Jiale Yu** | Core Developer · Mirage Mobile Author | [@dawalishi821](https://github.com/dawalishi821) |
| **Pikachu Ren** | Developer | [@PIKACHUIM](https://github.com/PIKACHUIM) |
| **Yinan Qin** | Developer | [@elysia-best](https://github.com/elysia-best) |

### Open-Source Acknowledgments

Mirage stands on the shoulders of remarkable open-source projects:
[MoltenVK](https://github.com/KhronosGroup/MoltenVK) · [FFmpeg](https://ffmpeg.org/) · [dav1d](https://code.videolan.org/videolan/dav1d) · [QuickJS](https://bellard.org/quickjs/) · [glslang](https://github.com/KhronosGroup/glslang) · [SPIRV-Reflect](https://github.com/KhronosGroup/SPIRV-Reflect) · [VulkanMemoryAllocator](https://github.com/GPUOpen-LibrariesAndSDKs/VulkanMemoryAllocator) · [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross) · [bcdec](https://github.com/iOrange/bcdec) · [Eigen](https://eigen.tuxfamily.org/) · [SteamKit2](https://github.com/SteamRE/SteamKit) · [DepotDownloader](https://github.com/SteamRE/DepotDownloader) · [Sparkle](https://sparkle-project.org/) · [Wine](https://www.winehq.org/) · [FEX](https://github.com/FEX-Emu/FEX) · [DXVK](https://github.com/doitsujin/dxvk)

### 💬 Community & Feedback

- **Bug Reports & Feature Requests**: [GitHub Issues](https://github.com/laobamac/MirageWallpaper/issues/new/choose)
- **QQ Group**: `2160040437`

### 💖 Support Mirage

Mirage remains free and open source. If it brightens your desktop, voluntary sponsorship directly supports ongoing maintenance and compatibility work:

- **Afdian**: [ifdian.net/a/laobamac](https://www.ifdian.net/a/laobamac)
- **USDT**: `0xFc0a5C52e3A085FEc7b077FE3D2C413114Bf880D`

<details>
<summary><b>Expand Afdian / WeChat Pay / Alipay QR Codes</b></summary>

<br />

<div align="center">
  <table>
    <tr>
      <td align="center"><img src="website/public/images/support/afdian.jpg" width="160" alt="Afdian" /><br /><sub><b>Afdian</b></sub></td>
      <td align="center"><img src="website/public/images/support/wechat-pay.png" width="160" alt="WeChat Pay" /><br /><sub><b>WeChat Pay</b></sub></td>
      <td align="center"><img src="website/public/images/support/alipay.jpg" width="160" alt="Alipay" /><br /><sub><b>Alipay</b></sub></td>
    </tr>
  </table>
</div>

</details>

---

## 📄 License

Licensed under the **[GNU General Public License v3.0 (GPL-3.0)](LICENSE)**. Third-party notices and licenses are included in the respective `Licenses/` directories across the repository.

<div align="center">
  <sub>Copyright © 2026 Xiaoci Wang. All rights reserved.</sub>
</div>
