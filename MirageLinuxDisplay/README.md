# MirageLinuxDisplay

MirageWallpaper 的 Linux 桌面显示集成层。它定义了基于 Unix 域套接字的 `mirage-display-v1` 协议，提供消费库、生产库、路由核心（broker）和 GPU 导入/导出工具；桌面环境通过插件接收渲染端传来的 DMA-BUF 帧，并把指针和窗口状态回传给渲染端。

X11 和 Wayland 都走桌面环境自己的集成点，不直接创建裸 X11 根窗口。目前只有 KDE Plasma 6 适配器可用，GNOME Shell 和通用的 layer-shell 消费者还在规划中（见 `docs/ARCHITECTURE.md`）。

文档站：https://elysia-best.github.io/MirageLinuxDisplay/

项目还在早期阶段，遇到问题请提 [Issue](https://github.com/elysia-best/MirageLinuxDisplay/issues/new/choose)，附上发行版、会话类型（X11/Wayland）、复现步骤和日志。

## 当前版本

- **库版本**：`0.3.0`（C++20 实现，`include/` 下只导出 C11/C++ 通用的 C ABI）
- **协议版本**：`mirage-display-v1.4`（以 `protocol/mirage_display_v1.xml` 为准）

0.3.0 把 `WINDOW_STATE` 扩展为 `{ flags, coverage_percent }`，协议小版本升到 v1.4，broker 不兼容旧小版本，升级后需要同时更新 MirageQt 和桌面端插件。

## 架构简述

```text
渲染端 (Scene / Web / Video)
         |  DMA-BUF + 显式同步
         v
   broker (嵌入在 MirageQt 中)
         |  $XDG_RUNTIME_DIR/mirage-wallpaper/display-v1.sock
         v
   libmirage_display
    /       |        \
  KDE    GNOME     layer-shell
(已实现) (规划中)    (规划中)
```

- **broker**（`include/mirage_display_broker.h`）：监听 `0600` 权限的 `AF_UNIX` socket，用 `SO_PEERCRED` 校验同 UID 对端，按稳定输出 ID 连接生产者和消费者。只转发协议消息和 FD，不做像素拷贝；生产者必须确认消费者所在的 DRM render node 后才能提交缓冲池。
- **消费库 / 生产库**（`include/mirage_display.h`、`include/mirage_display_producer.h`）：非阻塞握手、缓冲池生命周期、显式同步、指针事件和窗口状态上报。
- **GPU 工具**（`gpu/`）：EGL（`EGL_EXT_image_dma_buf_import`）和 Vulkan（external memory FD / DRM modifier）导入，以及 syncobj 扇出与释放。
- **KDE 适配器**（`adapters/kde/`）：Qt Quick 显示项 + Plasma 6 壁纸包，支持 OpenGL/EGL 和 Vulkan 两种后端、多屏、旋转缩放、指针转发和窗口状态检测。

## 目录结构

```text
include/         公开 C ABI 头文件
protocol/        mirage-display-v1 协议 XML
src/             核心库（编解码、协议、broker、consumer、producer、同步）
gpu/             EGL / Vulkan DMA-BUF 工具
adapters/kde/    KDE Plasma 6 适配器（QML 插件 + 壁纸包）
examples/        headless consumer 和 mock broker 示例
tests/           单元测试
docs/            架构、协议和适配器文档
website/         文档网站（Astro + Starlight）
```

## 构建核心库与测试

以下命令在 `MirageLinuxDisplay/` 目录下执行：

```sh
cmake -S . -B build -G Ninja -DMIRAGE_DISPLAY_BUILD_TESTS=ON
cmake --build build
ctest --test-dir build --output-on-failure
```

检测到对应开发库时会自动开启 Vulkan / EGL 工具，也可以用 `-DMIRAGE_DISPLAY_WITH_VULKAN=OFF` 或 `-DMIRAGE_DISPLAY_WITH_EGL=OFF` 手动关闭。

## 构建 KDE Plasma 插件

壁纸包是自包含的（内置原生 QML 模块），由 `mirage-wallpaper-package` 目标单独打包。依赖 CMake >= 3.20、Ninja、Qt 6.5+（Gui、Qml、Quick）、pkg-config 和 EGL/GLESv2 开发包。

在 `MirageLinuxDisplay/` 目录下执行：

```sh
cmake -S . -B build-kde-package -G Ninja \
  -DMIRAGE_DISPLAY_PLUGIN_QML=ON \
  -DMIRAGE_DISPLAY_WITH_EGL=ON \
  -DMIRAGE_DISPLAY_QML_URI=Mirage.DisplayEmbed
cmake --build build-kde-package --target mirage-wallpaper-package
```

产物位于 `build-kde-package/adapters/kde/mirage-wallpaper-0.3.0.zip`。

如果之前已经配置过 `build-kde-package`，改完协议或 C++ 代码后直接重新运行上面的 `cmake --build` 即可触发重编译和重新打包。

> 根目录 CPack 生成的 `mirage-linux-display-<version>-Linux.zip` 是核心库发行包，不是 Plasma 壁纸包，不能给 `kpackagetool6` 用。

## 安装、升级与卸载 KDE 插件

**首次安装：**

```sh
kpackagetool6 -t Plasma/Wallpaper \
  -i build-kde-package/adapters/kde/mirage-wallpaper-0.3.0.zip
```

**升级（已安装过旧版本时用 `-u`，直接用 `-i` 会报错）：**

```sh
kpackagetool6 -t Plasma/Wallpaper \
  -u build-kde-package/adapters/kde/mirage-wallpaper-0.3.0.zip
```

升级后，由于 `plasmashell` 进程里已经加载了旧的 `.so`，需要重启 `plasmashell` 才会生效：

```sh
systemctl --user restart plasma-plasmashell
```

没有 systemd 用户服务的话也可以用：

```sh
kquitapp6 plasmashell && kstart plasmashell
```

**卸载：**

```sh
kpackagetool6 -t Plasma/Wallpaper -r org.mirage.wallpaper
```

装好后在“配置桌面与壁纸”里选择 **MirageWallpaper** 即可。

## 文档与贡献

- `docs/ARCHITECTURE.md`：架构与实现进度
- `docs/protocol.md`：线上协议说明
- `docs/adapters.md`：适配器职责与边界
- `adapters/kde/README.md`：KDE 适配器细节与 Vulkan 配置说明

提 PR 前请确认：

1. 核心库在 `-Wall -Wextra -Wpedantic -Werror` 下无警告通过；
2. `ctest` 全量通过；
3. `include/` 下的 C ABI 如有变更，同步更新版本号、协议 XML 和文档；
4. 不要提交构建目录、`_CPack_*` 或生成的 `.zip`。

## 许可证

KDE 壁纸包（`adapters/kde/wallpaper/metadata.json`）声明 **GPL-3.0-or-later**。本项目与 Valve、Steam 或 Wallpaper Engine 无关。
