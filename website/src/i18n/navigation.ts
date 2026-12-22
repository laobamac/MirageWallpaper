//
//  navigation.ts
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import type { Locale } from './config';

export interface DocNavItem {
  slug: string;
  titles: Record<Locale, string>;
  badge?: string;
}

export interface DocNavSection {
  id: string;
  titles: Record<Locale, string>;
  items: DocNavItem[];
}

export const DOC_SECTIONS: DocNavSection[] = [
  {
    id: 'getting-started',
    titles: {
      'zh-cn': '入门指南',
      'zh-tw': '入門指南',
      en: 'Getting Started',
    },
    items: [
      {
        slug: 'getting-started/overview',
        titles: {
          'zh-cn': '概览与系统要求',
          'zh-tw': '概覽與系統需求',
          en: 'Overview & Requirements',
        },
      },
      {
        slug: 'getting-started/installation',
        titles: {
          'zh-cn': '下载、安装与更新',
          'zh-tw': '下載、安裝與更新',
          en: 'Install & Auto-Updates',
        },
      },
    ],
  },
  {
    id: 'guide',
    titles: {
      'zh-cn': '桌面体验与指南',
      'zh-tw': '桌面體驗與指南',
      en: 'Desktop Guide',
    },
    items: [
      {
        slug: 'guide/library-and-workshop',
        titles: {
          'zh-cn': '壁纸库与内置创意工坊',
          'zh-tw': '桌布庫與內建工作坊',
          en: 'Library & Steam Workshop',
        },
      },
      {
        slug: 'guide/customization-and-playlists',
        titles: {
          'zh-cn': '自定义、多屏与刘海适配',
          'zh-tw': '自訂、多螢幕與瀏海適配',
          en: 'Customization & Displays',
        },
      },
      {
        slug: 'guide/power-and-rules',
        titles: {
          'zh-cn': '智能节能与播放规则',
          'zh-tw': '智慧節能與播放規則',
          en: 'Power & Playback Rules',
        },
      },
      {
        slug: 'guide/offline-baking',
        titles: {
          'zh-cn': '4K 离线烘焙引擎',
          'zh-tw': '4K 離線烘焙引擎',
          en: '4K Offline Baking',
        },
        badge: '4K',
      },
    ],
  },
  {
    id: 'macos',
    titles: {
      'zh-cn': 'macOS 系统集成',
      'zh-tw': 'macOS 系統整合',
      en: 'macOS Integration',
    },
    items: [
      {
        slug: 'macos/screensaver',
        titles: {
          'zh-cn': '独立系统屏保',
          'zh-tw': '獨立系統螢幕保護程式',
          en: 'Native Screen Saver',
        },
      },
      {
        slug: 'macos/dynamic-lock-screen',
        titles: {
          'zh-cn': '动态锁屏双方案',
          'zh-tw': '動態鎖定畫面雙方案',
          en: 'Dynamic Lock Screen',
        },
        badge: 'A / B',
      },
    ],
  },
  {
    id: 'engines',
    titles: {
      'zh-cn': '三大原生渲染引擎',
      'zh-tw': '三大原生渲染引擎',
      en: 'Native Render Engines',
    },
    items: [
      {
        slug: 'engines/scene-renderer',
        titles: {
          'zh-cn': 'SceneRenderer 场景引擎',
          'zh-tw': 'SceneRenderer 場景引擎',
          en: 'SceneRenderer',
        },
      },
      {
        slug: 'engines/video-renderer',
        titles: {
          'zh-cn': 'VideoRenderer 视频引擎',
          'zh-tw': 'VideoRenderer 影片引擎',
          en: 'VideoRenderer',
        },
      },
      {
        slug: 'engines/web-renderer',
        titles: {
          'zh-cn': 'WebRenderer 网页引擎',
          'zh-tw': 'WebRenderer 網頁引擎',
          en: 'WebRenderer',
        },
      },
    ],
  },
  {
    id: 'ecosystem',
    titles: {
      'zh-cn': '配套生态',
      'zh-tw': '配套生態',
      en: 'Ecosystem',
    },
    items: [
      {
        slug: 'ecosystem/mirage-editor',
        titles: {
          'zh-cn': 'Mirage Editor 配套编辑器',
          'zh-tw': 'Mirage Editor 配套編輯器',
          en: 'Mirage Editor',
        },
        badge: 'ARM64',
      },
      {
        slug: 'ecosystem/mirage-mobile-sync',
        titles: {
          'zh-cn': 'Mirage Mobile 与跨端互传',
          'zh-tw': 'Mirage Mobile 與跨裝置互傳',
          en: 'Mirage Mobile & Sync v2',
        },
      },
    ],
  },
  {
    id: 'developers',
    titles: {
      'zh-cn': '开发者与项目',
      'zh-tw': '開發者與專案',
      en: 'Developers & Project',
    },
    items: [
      {
        slug: 'developers/build-from-source',
        titles: {
          'zh-cn': '从源码构建与仓库结构',
          'zh-tw': '從原始碼建置與架構',
          en: 'Build from Source',
        },
      },
      {
        slug: 'developers/troubleshooting-and-about',
        titles: {
          'zh-cn': '故障排查、团队与协议',
          'zh-tw': '疑難排解、團隊與授權',
          en: 'Troubleshooting & License',
        },
      },
    ],
  },
];

export const FLAT_DOC_ITEMS: DocNavItem[] = DOC_SECTIONS.flatMap((s) => s.items);
