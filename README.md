<!--
  MirageWallpaper
  Copyright © 2026 王孝慈. All rights reserved.
-->

<p align="center">
  <img src="Mirage/Mirage%20Wallpaper/Resources/Assets.xcassets/AppIcon.appiconset/icon_256.png" width="128" alt="Mirage 图标">
</p>

<h1 align="center">Mirage</h1>

<p align="center">
  在 macOS 上播放、定制与分享 Wallpaper Engine 的场景、网页和视频壁纸。
</p>

<p align="center">
  <strong><a href="https://github.com/laobamac/MirageWallpaper/releases/latest">下载正式版</a></strong> ·
  <a href="#主要功能">主要功能</a> ·
  <a href="#从源码构建">从源码构建</a> ·
  <a href="#支持-mirage">支持项目</a> ·
  <a href="#开发团队">开发团队</a> ·
  <a href="README_EN.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/laobamac/MirageWallpaper/actions/workflows/build-macos.yml"><img alt="Build macOS App" src="https://github.com/laobamac/MirageWallpaper/actions/workflows/build-macos.yml/badge.svg"></a>
  <img alt="macOS" src="https://img.shields.io/badge/macOS-14.2%2B-000000?logo=apple&logoColor=white">
  <img alt="Architecture" src="https://img.shields.io/badge/architecture-x86__64%20%7C%20arm64-blue">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white">
  <img alt="C++" src="https://img.shields.io/badge/C%2B%2B-20-00599C?logo=cplusplus&logoColor=white">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-GPL--3.0-blue"></a>
</p>

## 主要功能

Mirage 使用 SwiftUI 和 AppKit 构建，支持从本地导入壁纸，也可以直接浏览 Steam 创意工坊。下载时，Apple Silicon Mac 请选择 `arm64`，Intel Mac 请选择 `x86_64`。

| 功能 | 使用方式 |
| --- | --- |
| **壁纸库** | 导入含 `project.json` 的目录或 `.mp4`、`.mov`、`.m4v` 视频。按类型、来源、标签和内容分级筛选，支持搜索、排序与收藏。 |
| **创意工坊** | 浏览趋势、最新、热门和高评分作品，管理订阅与预设。在工坊或「已订阅」中长按并拖动可多选，再批量下载。 |
| **画面调节** | 按显示器和壁纸分别调节亮度、对比度和饱和度。还可设置音量、速度、填充方式、位置和作品自带的属性。 |
| **多屏播放** | 为不同显示器安排播放列表，按时间、星期、登录或视频结束切换。可针对全屏应用、其他音频、屏幕休眠和电池供电设置播放规则。 |
| **屏保与锁屏** | 独立屏保与两套实验性动态锁屏均支持场景、视频和已信任的网页壁纸，可分别跟随指定显示器。方案 A 需要 macOS 26 或更高版本，方案 B 需要 macOS 14.2 或更高版本。 |
| **编辑与烘焙** | 用 Mirage Editor 编辑并预览工程，或在「已安装」中多选壁纸，按统一参数批量烘焙为视频。 |

### 在设备间传送壁纸

在「移动端」中选择接收端使用的应用，完成配对后即可从「已安装」单张或批量发送。

- **Mirage 互传**　在局域网内与另一台 Mac 或安装了 [Mirage Mobile](https://github.com/dawalishi821/MirageMobile/) 的 Android 设备双向传送原版场景、网页和视频壁纸。支持 PIN 或二维码配对、传输校验与断点续传。
- **官方 App (MPKG)**　向 Wallpaper Engine Android 发送视频和场景壁纸，也可导出 `.mpkg` 文件。场景可保留动态效果或预渲染为视频。

> [!NOTE]
> Mirage 仍处于早期开发阶段，复杂场景的特效、脚本和材质可能存在差异。遇到问题时，请在 [GitHub Issues](https://github.com/laobamac/MirageWallpaper/issues/new/choose) 提供系统与应用版本、复现步骤、预期与实际结果及相关日志，也可以加入 **QQ 交流群 2160040437**。

<details>
<summary>更多播放与桌面选项</summary>

- 支持登录启动和菜单栏控制。可开启「刘海屏优化」，只将静态桌面图顶部的刘海区域设为黑色。
- 播放列表可按顺序或随机切换，支持定时轮换与过渡效果。播放规则可选择继续、静音、暂停或停止。点按墙纸显示桌面时可自动恢复播放。
- 网页壁纸首次运行前需确认信任，可响应鼠标事件。屏保与动态锁屏中的网页动画和视频静音播放。
- 屏保和动态锁屏可分别跟随桌面与播放列表，默认跟随系统主显示器。独立屏保保留当前预设和自定义属性，退出 Mirage 后仍可运行。

</details>

## 支持 Mirage

Mirage 会继续免费开放开发。如果它为你的桌面带来了价值，欢迎按自己的意愿赞助；每一份支持都会用于持续维护、兼容性改进和新功能开发。赞助完全自愿，不影响任何功能使用。

| 爱发电 | 微信支付 | 支付宝 |
| --- | --- | --- |
| <a href="https://www.ifdian.net/a/laobamac"><img src="Mirage/Mirage%20Wallpaper/Resources/Sponsorship/afdian.jpg" width="180" alt="在爱发电赞助 laobamac"></a><br>点击二维码或图片打开爱发电 | <img src="Mirage/Mirage%20Wallpaper/Resources/Sponsorship/wechat-pay.png" width="180" alt="微信支付赞助二维码"> | <img src="Mirage/Mirage%20Wallpaper/Resources/Sponsorship/alipay.jpg" width="180" alt="支付宝赞助二维码"> |

海外用户也可以赞助 USDT：

```text
0xFc0a5C52e3A085FEc7b077FE3D2C413114Bf880D
```

转账前请自行确认网络、地址和金额。

<p align="center">
  <a href="https://trendshift.io/repositories/119636?utm_source=trendshift-badge&amp;utm_medium=badge&amp;utm_campaign=badge-trendshift-119636" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/trendshift/repositories/119636/daily?language=C%2B%2B" alt="laobamac%2FMirageWallpaper | Trendshift" width="250" height="55"/></a>
</p>

## 渲染架构

| 组件 | 技术 | 职责 |
| --- | --- | --- |
| Mirage | SwiftUI、AppKit | 界面、壁纸库、创意工坊、设置、进程管理和系统集成 |
| SceneWallpaper | C++20、Vulkan、MoltenVK | `scene.pkg` / `scene.json`、材质、粒子、LUT、文字和用户属性 |
| WebWallpaper | Objective-C++、WKWebView | HTML 壁纸、JavaScript、媒体、鼠标事件和用户属性 |
| VideoWallpaper | Objective-C++、AVFoundation | 视频循环、音量、速度和填充模式 |
| MirageScreenSaver | Swift、WebKit、AVFoundation、Metal | 独立安装的动态屏保宿主 |

渲染器作为独立进程运行。Mirage 通过标准输入发送逐行 JSON 控制消息，因此单个渲染器异常不会直接破坏主应用状态。

## Steam 创意工坊

Mirage 支持二维码、密码和 Steam Guard 登录，刷新令牌保存在 macOS 钥匙串中。浏览与登录使用不同的服务。

| 用途 | 服务 | 是否需要 API Key |
| --- | --- | --- |
| 浏览、搜索和读取作品信息 | Steam Web API | 是 |
| 登录、Steam Guard 和下载作品 | 内置 Steam 服务（SteamKit2；下载流程参考 DepotDownloader） | 否，需要 Steam 账户 |

应用内置的 Steam Web API Key 只用于首次浏览，并由所有用户共享。建议在“设置 → 通用 → Steam API Key”中填写自己的 Key，以避免共享额度繁忙。Key 可在 [Steam Web API Key 申请页面](https://steamcommunity.com/dev/apikey) 获取。

中国大陆用户可以在设置中选择 SteamCF 浏览镜像。镜像只代理创意工坊浏览 API，不会加速 Steam 登录或内容下载，并且仅允许中国大陆用户访问。

Mirage 将下载内容写入自己的目录，不复用系统 Steam 客户端的数据：

```text
~/Library/Application Support/Mirage/Workshop/content/431960
```

登录成功后，Steam 会话会在 Mirage 运行期间持续保持。Mirage 使用共享会话并行解析作品，并通过受限的 CDN 分块并发公平地服务最多三个作品；可查看每项下载的进度、速度与预计剩余时间，取消单个任务不会中断其他下载。

Mirage 直接依赖 SteamKit2 与 Valve 服务通信。清单解析、CDN 服务器选择、分块下载、校验和断点复用的整体设计参考了 DepotDownloader；Mirage 使用自己的应用内服务和任务调度，不包含 DepotDownloader 命令行程序，也不会启动外部下载器。

创意工坊预设会在浏览页、详情页、下载管理和“已安装”中明确标记。预设本身只保存属性与附带素材，并依赖一个基础壁纸：基础壁纸已经安装时，点击预设会直接应用并打开自定义侧栏；尚未安装时，Mirage 会显示基础壁纸名称和大小，询问是否一起下载。预设与基础壁纸都会保留为独立的已安装项目。

## 壁纸包格式

壁纸目录以 `project.json` 为入口：

```text
wallpaper-folder/
├── project.json
├── preview.jpg
└── wallpaper-file
```

最小视频壁纸示例：

```json
{
  "title": "My Wallpaper",
  "type": "video",
  "file": "demo.mp4",
  "preview": "preview.jpg"
}
```

| `type` | 常见入口 | 渲染方式 |
| --- | --- | --- |
| `scene` | `scene.pkg`、`scene.json` | SceneWallpaper |
| `web` | HTML 文件，通常为 `index.html` | WebWallpaper |
| `video` | 常见视频文件 | VideoWallpaper |

Mirage 会解析作品声明的入口文件，并对部分非标准目录布局进行兼容查找。目录仍必须包含有效的 `project.json`。

## 系统与构建要求

- Intel Mac（`x86_64`）或 Apple Silicon Mac（`arm64`）
- macOS 14.2 或更高版本
- 可选的 Mirage Editor 需要持有 Wallpaper Engine 永久自有许可证的 Steam 账号，Apple Silicon Mac 另需 macOS 26.5 或更高版本
- 完整版 Xcode
- Homebrew
- CMake 4.3.1 或更高版本
- [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0)
- Homebrew LLVM、Ninja、pkg-config、MoltenVK、Vulkan Loader/Headers、glslang、GLFW、FreeType、Fontconfig、LZ4 和 FFmpeg

安装依赖：

```bash
xcode-select --install
brew install cmake ninja pkg-config llvm molten-vk vulkan-loader vulkan-headers \
  glslang glfw freetype fontconfig lz4 ffmpeg dav1d nasm
```

渲染器构建脚本会自动构建固定版本的仅解码 FFmpeg。场景移动端导出使用内置的 C++ 转换器，不依赖外部 `ffmpeg` CLI 或 `EtcTool`。dav1d 用于 AV1 解码，nasm 用于 Intel 汇编优化。

## 从源码构建

```bash
git clone https://github.com/laobamac/MirageWallpaper.git
cd MirageWallpaper

./scripts/build_all.sh

open "Mirage/dist/Mirage.app"
```

最终 App 位于：

```text
Mirage/dist/Mirage.app
```

App 内包含可在“设置 → 屏保”中安装的 `MirageScreenSaver.saver`。屏保组件会被复制到当前用户的 `~/Library/Screen Savers`，不要求 Mirage 主程序保持运行。场景屏保运行库和所需资源由打包脚本一并嵌入。

`build_all.sh` 会按顺序构建三个渲染器、Steam 服务和主程序，并完成 App Bundle 打包。Debug 构建使用 `./scripts/build_all.sh debug`；只重建主程序时可使用 `./scripts/build_all.sh app`。

### 本地配置内置 Steam Web API Key

源码不包含默认 API Key。本地完整打包时，可以把 Key 放入已被 Git 忽略的文件：

```bash
mkdir -p .secrets
chmod 700 .secrets
printf '%s\n' 'YOUR_32_CHARACTER_STEAM_WEB_API_KEY' > .secrets/steam_web_api_key
chmod 600 .secrets/steam_web_api_key
```

`Mirage/scripts/build.sh` 会读取该文件，通过临时 xcconfig 写入 App 的 Info.plist，并在构建结束后删除临时配置。也可以只对当前命令传入环境变量：

```bash
MIRAGE_STEAM_WEB_API_KEY='YOUR_32_CHARACTER_STEAM_WEB_API_KEY' \
  ./Mirage/scripts/build.sh Release
```

没有内置 Key 时 App 仍可正常编译，开发者可以在运行后的设置中填写自己的 Key。

## GitHub Actions 自动打包

[macOS 发布工作流](.github/workflows/build-macos.yml) 在 `macos-15-intel` 和 `macos-26` 上分别构建 Intel 和 Apple Silicon 版本。推送 `v*` 标签会构建正式版，普通代码推送到 `main` 会构建预览版，也可在 Actions 中手动构建。仅修改文档或网站时跳过应用构建。以 `chore(release): bump version` 开头的版本提交在 `main` 上跳过编译。

首次运行前，在仓库的 **Settings → Secrets and variables → Actions** 中添加 Repository Secret：

```text
MIRAGE_STEAM_WEB_API_KEY      32 位 Steam Web API Key
MIRAGE_SPARKLE_PRIVATE_KEY    Mirage 专用 Sparkle Ed25519 私钥
APPLE_DEVELOPER_ID_APPLICATION_P12             Base64 编码的 Developer ID Application P12 证书
APPLE_DEVELOPER_ID_APPLICATION_P12_PASSWORD    P12 证书密码
APPLE_NOTARY_APPLE_ID                          Apple ID
APPLE_NOTARY_PASSWORD                          Apple ID 专用密码
APPLE_DEVELOPER_TEAM_ID                        Apple Developer Team ID
```

如果本机安装了 GitHub CLI，也可以执行：

```bash
gh secret set MIRAGE_STEAM_WEB_API_KEY < .secrets/steam_web_api_key
```

`MIRAGE_SPARKLE_PRIVATE_KEY` 只用于 Actions 生成 Ed25519 签名的更新包和 appcast。它绝不能提交到仓库；应保留登录钥匙串中的原始密钥，并另存一份离线备份。客户端仅包含可公开的公钥。

如需在同一次 Action 中编译免登录下载组件，将组件源码放在独立的 **Private** 仓库，再为 MirageWallpaper 配置：

| 类型 | 名称 | 内容 |
| --- | --- | --- |
| Repository Variable | `MIRAGE_DIRECT_WORKSHOP_REPOSITORY` | 私有组件仓库的 `owner/name` |
| Repository Variable | `MIRAGE_DIRECT_WORKSHOP_REF` | 私有组件的完整 40 位提交 SHA，两种架构使用同一版本 |
| Repository Secret | `MIRAGE_DIRECT_WORKSHOP_DEPLOY_KEY` | 仅用于读取上述私有仓库的 SSH 部署私钥；对应公钥加入私有仓库 Deploy keys，不启用写权限 |

私有仓库须包含 `Service`、`Tests/Tests.csproj`、`Tests/Program.cs`、`build.sh` 和 `LICENSE`；保留原来的 `Service/VerificationKey.cs` 公钥，不要重新生成签名身份。`secrets/`、签发私钥和测试激活码均不提交，也不配置到 Actions。工作流在 runner 临时目录读取指定提交，运行私有组件测试并编译，仅将 `dist` 二进制打入 App；私有源码和编译日志不会作为 artifact 上传。打包后会验证辅助进程可以运行，并拒绝无效激活码。

三项全部未配置时构建普通版本；配置不完整或私有组件构建失败时整个任务失败，避免悄悄发布缺少功能的版本。更新组件后修改 `MIRAGE_DIRECT_WORKSHOP_REF`，再手动运行 Action 或触发下一次主仓库构建。只更新私有仓库不会自动触发主仓库。

工作流将 Git 提交和 `git rev-list --count` 生成的构建号写入应用。Sparkle 只安装构建号更高的版本。

- 正式版使用 `.github/release-notes/<标签>.md` 生成 GitHub Release 和 Sparkle 更新说明。GitHub 默认显示中文，可展开英文。应用内直接显示两种语言。
- 预览版更新滚动发布的 `prerelease` 和 Sparkle 的 beta 频道。用户可在「设置 → 软件更新」中开启「接收测试版更新」。
- Mirage 默认自动检查正式版，经用户确认后下载和安装。关闭自动检查后仍可手动检查。
- 两种架构各自使用独立的 appcast。Sparkle 签名覆盖更新包和包含更新说明的 appcast。

App 更新后的下一次启动会同时检查已经安装到 `~/Library/Screen Savers` 的 Mirage 屏保组件；仅当其构建号落后于 App 内置组件时才会原子替换并重启相关系统屏保服务。

GitHub Secrets 可以避免 Key 出现在仓库和普通构建日志中，但无法让客户端内置 Key 成为真正的秘密：发布后的 App 必须包含它，有能力分析 App 的人仍可以提取。若未来需要不可提取的凭据，应把对应请求放到受控服务端，由服务端持有 Key；不要依赖客户端混淆。

Workflow 会在临时钥匙串中导入 Developer ID Application 证书，以 Hardened Runtime 和安全时间戳签名完整 App，提交 Apple 公证、装订公证凭证，并在打包前通过签名、公证凭证和 Gatekeeper 校验。Sparkle Ed25519 签名继续独立保护后续更新的真实性。

## 数据目录

| 数据 | 默认位置 |
| --- | --- |
| Mirage 本地壁纸 | `~/Library/Application Support/Mirage/Wallpapers` |
| Mirage 创意工坊下载内容 | `~/Library/Application Support/Mirage/Workshop/content/431960` |
| 系统 Steam 创意工坊内容 | `~/Library/Application Support/Steam/steamapps/workshop/content/431960` |
| 创意工坊预览缓存 | `~/Library/Caches/Mirage/WorkshopCache` |
| 壁纸运行时设置 | `UserDefaults` |
| 动态屏保配置 | `~/Library/Application Support/Mirage/screensaver.json` |
| 已安装动态屏保 | `~/Library/Screen Savers/MirageScreenSaver.saver` |

Mirage 会同时发现系统 Steam、Mirage 下载目录和自定义目录中的有效作品。

## 仓库结构

```text
.
├── Mirage/                 # SwiftUI / AppKit 主应用与打包脚本
│   └── Mirage Screen Saver/ # 独立动态屏保目标
├── SteamService/           # SteamKit2 登录服务与参考 DepotDownloader 设计的下载器
├── SceneRenderer/          # C++20 + Vulkan/MoltenVK 场景渲染器
├── WebRenderer/            # WKWebView 网页渲染器
├── VideoRenderer/          # AVFoundation 视频渲染器
├── assets/                 # 场景运行时资源、材质、着色器、字体和 LUT
├── .github/workflows/      # macOS 自动构建与打包
└── LICENSE
```

## 独立调试渲染器

```bash
SceneRenderer/build/macos-clang-release/Tools/SceneViewer/SceneViewer <scene.pkg>
WebRenderer/build/release/Tools/WebViewer/WebViewer <web-wallpaper-directory>
VideoRenderer/build/release/Tools/VideoViewer/VideoViewer <video-wallpaper-directory>
```

桌面 Host 分别输出到各项目构建目录下的 `Tools/SceneWallpaper`、`Tools/WebWallpaper` 和 `Tools/VideoWallpaper`。

## 贡献

提交前请至少确认：

1. 三个渲染器可以独立构建；
2. `./scripts/build_all.sh` 能生成完整 App Bundle；
3. App Bundle 中包含三个渲染器、运行时动态库、MoltenVK ICD 和 `assets`；
4. 没有提交 API Key、Steam 登录数据、构建目录或用户壁纸。

## 开发团队

| 姓名 | 身份 | GitHub |
| --- | --- | --- |
| Xiaoci Wang | 项目作者 · 开发者 | [@laobamac](https://github.com/laobamac) |
| Jiale Yu | 开发者 | [@dawalishi821](https://github.com/dawalishi821) |
| Pikachu Ren | 开发者 | [@PIKACHUIM](https://github.com/PIKACHUIM) |
| Yinan Qin | 开发者 | [@elysia-best](https://github.com/elysia-best) |

## 鸣谢

- [SteamKit2](https://github.com/SteamRE/SteamKit) — Mirage 内置 Steam 服务的直接依赖，版本 3.4.0，使用 LGPL-2.1 许可证
- [DepotDownloader](https://github.com/SteamRE/DepotDownloader) — 创意工坊清单、CDN 分块下载与校验流程的重要设计参考，使用 GPL-2.0 许可证；Mirage 不捆绑其可执行程序
- [MoltenVK](https://github.com/KhronosGroup/MoltenVK) 提供运行时转译
- [wallpaper-engine-mac](https://github.com/MrWindDog/wallpaper-engine-mac) 的UI框架 
- [waywallen/ParticleSystem](https://github.com/waywallen/open-wallpaper-engine/blob/main/src/Scene/Particle/ParticleSystem.cpp) 的粒子系统 
- [laobamac/OpenMetalWallpaper](https://github.com/laobamac/OpenMetalWallpaper) 的模型解析 
- [rstd](https://github.com/hypengw/rstd)

## 许可证

Mirage 使用 [GPL-3.0](LICENSE) 发布。Steam 服务相关第三方声明位于 [`SteamService/Licenses`](SteamService/Licenses)，其余第三方代码与资源继续遵循各自许可证。Mirage 与 Valve、Steam 或 Wallpaper Engine 没有关联，也未获得其官方认可。

`StandaloneEditor/` 中的独立编辑器适配代码按其 [README](StandaloneEditor/README.md#许可与商业条款) 所述专有条款提供，不属于主项目的 GPL-3.0 授权范围。Wallpaper Engine 的专有程序、界面代码及资源不包含在本仓库中。

可选的免登录工坊下载默认关闭，需要在「设置 → 通用」输入本机专用激活码。该模式仅支持下载，不支持 Steam 订阅、收藏或评论。其独立辅助组件不包含在本开源仓库中；未提供该组件的构建仍可正常使用 Steam 下载。发布构建通过 `MIRAGE_DIRECT_WORKSHOP_BUNDLE` 指定预编译组件目录，勿将私有源码或激活签发材料加入仓库。
