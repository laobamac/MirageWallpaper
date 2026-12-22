//
//  translations.ts
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import type { Locale } from './config';

export interface SiteStrings {
  brandTagline: string;
  nav: {
    docs: string;
    engines: string;
    editor: string;
    mobile: string;
    download: string;
    searchPlaceholder: string;
    searchShortcut: string;
  };
  docs: {
    onThisPage: string;
    previous: string;
    next: string;
    editOnGithub: string;
    allDocs: string;
    copyCode: string;
    copied: string;
    searchTitle: string;
    searchEmpty: string;
    searchNoResults: string;
    searchHint: string;
    close: string;
    menu: string;
  };
  footer: {
    description: string;
    product: string;
    documentation: string;
    community: string;
    releases: string;
    issues: string;
    qqGroup: string;
    afdian: string;
    mirageMobile: string;
    licenseNote: string;
    copyright: string;
  };
  wallpaperCredit: string;
}

export const SITE_STRINGS: Record<Locale, SiteStrings> = {
  'zh-cn': {
    brandTagline: '让每一帧 Mac 桌面流动生光——原生 macOS 动态壁纸引擎与跨端生态',
    nav: {
      docs: '文档',
      engines: '渲染引擎',
      editor: 'Mirage Editor',
      mobile: '跨端生态',
      download: '下载',
      searchPlaceholder: '搜索文档…',
      searchShortcut: '⌘K',
    },
    docs: {
      onThisPage: '本页目录',
      previous: '上一篇',
      next: '下一篇',
      editOnGithub: '在 GitHub 上反馈此页',
      allDocs: '文档导航',
      copyCode: '复制',
      copied: '已复制',
      searchTitle: '搜索 Mirage 文档',
      searchEmpty: '输入关键词搜索引擎架构、动态锁屏、编辑器、同步协议或构建命令…',
      searchNoResults: '未找到相关文档内容',
      searchHint: '使用 ↑↓ 选择，Enter 跳转，ESC 关闭',
      close: '关闭',
      menu: '目录',
    },
    footer: {
      description: '从渲染底层到桌面体验全链路原生重构的 macOS 动态壁纸平台。',
      product: '产品生态',
      documentation: '核心文档',
      community: '社区与支持',
      releases: 'GitHub Releases',
      issues: '问题反馈',
      qqGroup: 'QQ 交流群：2160040437',
      afdian: '爱发电赞助',
      mirageMobile: 'Mirage Mobile (Android)',
      licenseNote: 'Mirage 主程序基于 GPL-3.0 开源；Mirage Editor 为闭源专有软件。',
      copyright: 'Copyright © 2026 王孝慈. All rights reserved.',
    },
    wallpaperCredit: '真实壁纸展示',
  },
  'zh-tw': {
    brandTagline: '讓每一幀 Mac 桌面流動生光——原生 macOS 動態桌布引擎與跨裝置生態',
    nav: {
      docs: '文件',
      engines: '渲染引擎',
      editor: 'Mirage Editor',
      mobile: '跨裝置生態',
      download: '下載',
      searchPlaceholder: '搜尋文件…',
      searchShortcut: '⌘K',
    },
    docs: {
      onThisPage: '本頁目錄',
      previous: '上一篇',
      next: '下一篇',
      editOnGithub: '在 GitHub 回報此頁問題',
      allDocs: '文件導覽',
      copyCode: '複製',
      copied: '已複製',
      searchTitle: '搜尋 Mirage 文件',
      searchEmpty: '輸入關鍵字搜尋引擎架構、動態鎖定畫面、編輯器、同步協定或建置指令…',
      searchNoResults: '找不到相關文件內容',
      searchHint: '使用 ↑↓ 選擇，Enter 前往，ESC 關閉',
      close: '關閉',
      menu: '目錄',
    },
    footer: {
      description: '從渲染底層到桌面體驗全鏈路原生重構的 macOS 動態桌布平台。',
      product: '產品生態',
      documentation: '核心文件',
      community: '社群與贊助',
      releases: 'GitHub Releases',
      issues: '問題回報',
      qqGroup: 'QQ 交流群：2160040437',
      afdian: '愛發電贊助',
      mirageMobile: 'Mirage Mobile (Android)',
      licenseNote: 'Mirage 主程式以 GPL-3.0 開源；Mirage Editor 為閉源專有軟體。',
      copyright: 'Copyright © 2026 王孝慈. All rights reserved.',
    },
    wallpaperCredit: '真實桌布展示',
  },
  en: {
    brandTagline: 'Alive on every frame of macOS — native live wallpaper engine and cross-device ecosystem.',
    nav: {
      docs: 'Docs',
      engines: 'Engines',
      editor: 'Mirage Editor',
      mobile: 'Ecosystem',
      download: 'Download',
      searchPlaceholder: 'Search docs…',
      searchShortcut: '⌘K',
    },
    docs: {
      onThisPage: 'On This Page',
      previous: 'Previous',
      next: 'Next',
      editOnGithub: 'Report an issue on GitHub',
      allDocs: 'Documentation',
      copyCode: 'Copy',
      copied: 'Copied',
      searchTitle: 'Search Mirage Docs',
      searchEmpty: 'Search render engines, dynamic lock screen, Mirage Editor, Sync v2, or build flags…',
      searchNoResults: 'No matching documentation found',
      searchHint: 'Use ↑↓ to navigate, Enter to open, ESC to close',
      close: 'Close',
      menu: 'Menu',
    },
    footer: {
      description: 'A full-stack native macOS live wallpaper platform rebuilt from the GPU renderers up.',
      product: 'Ecosystem',
      documentation: 'Documentation',
      community: 'Community & Support',
      releases: 'GitHub Releases',
      issues: 'GitHub Issues',
      qqGroup: 'QQ Community: 2160040437',
      afdian: 'Support on Afdian',
      mirageMobile: 'Mirage Mobile (Android)',
      licenseNote: 'Mirage is open source under GPL-3.0; Mirage Editor is proprietary closed-source software.',
      copyright: 'Copyright © 2026 Xiaoci Wang. All rights reserved.',
    },
    wallpaperCredit: 'Real Wallpaper',
  },
};
