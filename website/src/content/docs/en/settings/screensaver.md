---
title: Screen Saver Settings
description: Screen saver component, screen saver wallpaper, and dynamic lock-screen options in Settings.
---

**Settings → Screen Saver** installs, configures, and manages Mirage's [live screen saver](/en/screensaver/overview/).

## Screen saver component

- **Install / Reinstall** copies `MirageScreenSaver.saver` to `~/Library/Screen Savers/` for the current user.
- **Uninstall** removes the installed `.saver` without affecting the wallpaper library.
- **Open System Screen Saver Settings** opens macOS Settings; after installing, you still need to select Mirage there.

## Screen saver wallpaper

The **Set the now-playing wallpaper as screen saver** button supports video, scene, and web wallpapers. The configuration saves the preset, custom properties, colors, and frame rate. Videos and scenes also preserve the fill mode. Web wallpapers preserve preset resource overlays and require the existing trust confirmation before configuration.

The screen saver is always silent. Web videos and animations keep playing, while audio-reactive effects receive silent input. The web frame rate setting primarily limits `requestAnimationFrame`; WebKit schedules CSS animations and video playback. **Screen saver follows desktop** also synchronizes web wallpapers. Dynamic lock screens continue to accept video and scene wallpapers only.

The screen saver uses an independent host, so the main Mirage app does not need to stay open. Custom changes to the same wallpaper are synchronized to the screen saver configuration.

## Dynamic lock screen

- Scheme A requires macOS 26 or later and uses an undocumented system API that may break after a system update.
- Scheme B requires macOS 14.2 or later, the Mirage screen saver component, and an undocumented system configuration format; it restores the previous desktop configuration after unlock.
- The schemes are mutually exclusive and support video and scene wallpapers only. Scheme B may require Full Disk Access with an unsigned development build.
