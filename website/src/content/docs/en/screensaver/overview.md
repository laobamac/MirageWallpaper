---
title: Live Screen Saver
description: Set a video, scene, or web wallpaper as a macOS screen saver that runs independently of the main Mirage app.
---

Mirage provides a standalone live screen saver component. **Settings → Screen Saver** and the wallpaper context menu support **video, scene, and web wallpapers**. You can also enable screen saver following for desktop wallpaper changes.

![Mirage live screen saver settings](/images/docs/settings-screensaver.webp)

## Install

1. Open **Settings → Screen Saver** and click **Install**. The component is copied to `~/Library/Screen Savers/MirageScreenSaver.saver` for the current user.
2. Click **Open System Screen Saver Settings** and select Mirage in macOS System Settings.

After an app update, Mirage checks and updates the installed screen saver on its next launch. You can also click **Reinstall** when needed. Uninstalling removes the `.saver` only; it does not remove your wallpaper library.

## Choose the wallpaper

**Set the now-playing wallpaper as screen saver** saves its preset, custom properties, colors, and frame rate. Videos and scenes also preserve the fill mode. Later customizations to the same wallpaper are synchronized to the screen saver configuration. Its host runs independently, so the main Mirage app does not need to stay open.

Web wallpapers use Mirage's existing WebKit engine and preserve preset resource overlays. Complete the existing web wallpaper trust confirmation before configuring one. The screen saver is always silent: web videos and animations continue playing, while audio-reactive effects receive silent input without capturing system audio. The web frame rate setting primarily limits `requestAnimationFrame`; WebKit schedules CSS animations and video playback.

Web resources in protected locations such as Desktop, Documents, or Downloads receive an independent runtime copy without modifying the original wallpaper. Each screen saver session loads a new page rather than taking over the desktop page's live state.

## Dynamic lock screen

The Screen Saver settings also expose two experimental dynamic lock-screen schemes; only one can be enabled at a time:

- **Scheme A**: available only on macOS 26 or later. It uses an undocumented system API; enabling it requires typing “我同意” or `Agree` in the confirmation sheet and then selecting Mirage in System Wallpaper settings.
- **Scheme B**: available on macOS 14.2 or later. It uses the installed Mirage screen saver to temporarily take over the lock-screen wallpaper slot and restores the previous desktop configuration after unlock. It also relies on an undocumented system configuration format.

Both schemes support video and scene wallpapers only and may stop working after a macOS update. With an unsigned development build, Scheme B may require enabling Mirage under **Privacy & Security → Full Disk Access**.
