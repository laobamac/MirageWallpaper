//
//  SystemArchitectureDiagram.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { motion } from 'motion/react';
import { useState } from 'react';
import type { Locale } from '../../i18n/config';

type NodeId = 'app' | 'scene' | 'video' | 'web' | 'system' | 'steam' | 'editor' | 'sync';

interface NodeInfo {
  id: NodeId;
  title: Record<Locale, string>;
  subtitle: string;
  detail: Record<Locale, string>;
  color: string;
}

const NODES: Record<NodeId, NodeInfo> = {
  app: {
    id: 'app',
    title: {
      'zh-cn': 'Mirage.app 控制面',
      'zh-tw': 'Mirage.app 控制面',
      en: 'Mirage.app Control Plane',
    },
    subtitle: 'SwiftUI · AppKit · Sparkle',
    detail: {
      'zh-cn': '原生 SwiftUI 界面负责多显示器调度、播放列表、实时属性、智能节能规则、烘焙队列与进程健康监控，与渲染进程完全隔离。',
      'zh-tw': '原生 SwiftUI 介面負責多螢幕調度、播放清單、即時屬性、智慧節能規則、烘焙佇列與行程健康監控，與渲染行程完全隔離。',
      en: 'Native SwiftUI control plane handling multi-display routing, playlists, live properties, power rules, bake queues, and isolated renderer lifecycle.',
    },
    color: '#6366f1',
  },
  scene: {
    id: 'scene',
    title: {
      'zh-cn': 'SceneRenderer 场景进程',
      'zh-tw': 'SceneRenderer 場景行程',
      en: 'SceneRenderer Process',
    },
    subtitle: 'C++20 · Vulkan · MoltenVK · MetalFX',
    detail: {
      'zh-cn': '独立运行 SceneWallpaper / SceneBaker / SceneScreenSaver；集成 QuickJS、glslang、SPIRV-Reflect、Eigen、VMA 与 Core Audio wavsen 音频响应。',
      'zh-tw': '獨立運行 SceneWallpaper / SceneBaker / SceneScreenSaver；整合 QuickJS、glslang、SPIRV-Reflect、Eigen、VMA 與 Core Audio wavsen 音訊響應。',
      en: 'Isolated SceneWallpaper / SceneBaker / SceneScreenSaver with QuickJS, glslang, SPIRV-Reflect, Eigen, VMA, MetalFX upscaling, and Core Audio wavsen.',
    },
    color: '#818cf8',
  },
  video: {
    id: 'video',
    title: {
      'zh-cn': 'VideoRenderer 视频进程',
      'zh-tw': 'VideoRenderer 影片行程',
      en: 'VideoRenderer Process',
    },
    subtitle: 'AVFoundation · VideoToolbox · FFmpeg 8.1.2',
    detail: {
      'zh-cn': '全系 VideoToolbox 硬解（H.264/HEVC/VP9/AV1/ProRes），配合定制纯解码器 FFmpeg 8.1.2 + dav1d 自动转码回退，支持磁盘/内存双加载。',
      'zh-tw': '全系 VideoToolbox 硬解（H.264/HEVC/VP9/AV1/ProRes），搭配客製純解碼器 FFmpeg 8.1.2 + dav1d 自動轉碼回退，支援磁碟/記憶體雙載入。',
      en: 'Full VideoToolbox hardware decode (H.264/HEVC/VP9/AV1/ProRes) with custom decoder-only FFmpeg 8.1.2 + dav1d transcode fallback and disk/memory loading.',
    },
    color: '#22d3ee',
  },
  web: {
    id: 'web',
    title: {
      'zh-cn': 'WebRenderer 网页进程',
      'zh-tw': 'WebRenderer 網頁行程',
      en: 'WebRenderer Process',
    },
    subtitle: 'Native WKWebView · vDSP 64-Band FFT',
    detail: {
      'zh-cn': '零第三方依赖原生 WKWebView，无 CEF 内存包袱；支持鼠标透传、Live2D 兼容层、64 频段实时频谱、NowPlaying 桥接与网页信任安全策略。',
      'zh-tw': '零第三方相依原生 WKWebView，無 CEF 記憶體負擔；支援滑鼠透傳、Live2D 相容層、64 頻段即時頻譜、NowPlaying 橋接與網頁信任安全策略。',
      en: 'Zero-dependency native WKWebView without CEF overhead; supports mouse passthrough, Live2D compat, Core Audio + vDSP 64-band FFT, NowPlaying, and trust checks.',
    },
    color: '#a855f7',
  },
  system: {
    id: 'system',
    title: {
      'zh-cn': 'macOS 屏保与动态锁屏',
      'zh-tw': 'macOS 螢幕保護與動態鎖屏',
      en: 'Screen Saver & Lock Screen',
    },
    subtitle: 'ScreenSaver.saver · WallpaperExtension.appex',
    detail: {
      'zh-cn': 'MirageScreenSaver.saver 独立于主程序运行；动态锁屏提供 macOS 26+ 系统壁纸扩展（方案 A）与 macOS 14.2+ 槽位接管（方案 B），支持自动跟随桌面。',
      'zh-tw': 'MirageScreenSaver.saver 獨立於主程式運行；動態鎖定畫面提供 macOS 26+ 系統桌布擴充（方案 A）與 macOS 14.2+ 槽位接管（方案 B），支援自動跟隨桌面。',
      en: 'Standalone MirageScreenSaver.saver plus Scheme A (macOS 26+ WallpaperExtension.appex) and Scheme B (macOS 14.2+ slot takeover) with Follow Desktop sync.',
    },
    color: '#10b981',
  },
  steam: {
    id: 'steam',
    title: {
      'zh-cn': 'MirageSteamService 服务',
      'zh-tw': 'MirageSteamService 服務',
      en: 'MirageSteamService',
    },
    subtitle: '.NET 10 · SteamKit2 · JSON IPC',
    detail: {
      'zh-cn': '独立单文件 .NET 10 服务，负责 Steam 鉴权、发现流、创意工坊分块断点下载、已订阅同步以及 Mirage Editor 的正版许可证校验。',
      'zh-tw': '獨立單檔 .NET 10 服務，負責 Steam 驗證、探索流、工作坊分塊斷點下載、已訂閱同步以及 Mirage Editor 的正版授權校驗。',
      en: 'Self-contained .NET 10 + SteamKit2 helper managing Steam auth, Discover feed, chunked resumable Workshop downloads, and Mirage Editor ownership verification.',
    },
    color: '#38bdf8',
  },
  editor: {
    id: 'editor',
    title: {
      'zh-cn': 'Mirage Editor 编辑器',
      'zh-tw': 'Mirage Editor 編輯器',
      en: 'Mirage Editor',
    },
    subtitle: 'ARM64 Wine+FEX · D3D11MetalInterop',
    detail: {
      'zh-cn': '按需独立下载的配套壁纸编辑器（不膨胀主程序包体），通过一次性票据启动，支持 Apple Silicon 原生 ARM64 Wine + FEX + DXVK 直出 Metal 共享纹理。',
      'zh-tw': '按需獨立下載的配套桌布編輯器（不膨脹主程式體積），透過一次性票據啟動，支援 Apple Silicon 原生 ARM64 Wine + FEX + DXVK 直出 Metal 共享紋理。',
      en: 'On-demand companion editor launched via one-time ticket; Apple Silicon runs native ARM64 Wine + FEX + DXVK + MoltenVK + D3D11MetalInterop shared textures.',
    },
    color: '#f59e0b',
  },
  sync: {
    id: 'sync',
    title: {
      'zh-cn': '跨端互传与移动生态',
      'zh-tw': '跨裝置互傳與行動生態',
      en: 'Mirage Sync v2 & Mobile',
    },
    subtitle: 'MRGSYNC1 · SPAKE2 · AES-GCM · .mpkg',
    detail: {
      'zh-cn': '通过 Bonjour + SPAKE2/ECDH-P256 + AES-GCM 与 Mirage Mobile 及其他 Mac 双向原版互传；同时内置 C++20 SceneMobileConverter 兼容 WE Android .mpkg。',
      'zh-tw': '透過 Bonjour + SPAKE2/ECDH-P256 + AES-GCM 與 Mirage Mobile 及其他 Mac 雙向原版互傳；同時內建 C++20 SceneMobileConverter 相容 WE Android .mpkg。',
      en: 'Bonjour + SPAKE2/ECDH-P256 + AES-GCM lossless sync with Mirage Mobile and Macs, plus C++20 SceneMobileConverter for Wallpaper Engine Android .mpkg.',
    },
    color: '#ec4899',
  },
};

export default function SystemArchitectureDiagram({ locale }: { locale: Locale }) {
  const [selected, setSelected] = useState<NodeId>('app');
  const current = NODES[selected];

  const hint =
    locale === 'en'
      ? 'Click any subsystem node to inspect IPC & isolation details'
      : locale === 'zh-tw'
        ? '點擊任意子系統節點檢視行程隔離與通訊細節'
        : '点击任意子系统节点查看进程隔离与通信细节';

  return (
    <div className="not-prose my-7 rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface)] p-4 sm:p-6 overflow-hidden">
      <div className="flex items-center justify-between gap-2 mb-4">
        <span className="text-xs font-mono uppercase tracking-wider text-[var(--accent)]">
          Architecture · Process Isolation
        </span>
        <span className="text-[11px] text-[var(--text-muted)]">{hint}</span>
      </div>

      <div className="w-full overflow-x-auto">
        <svg viewBox="0 0 860 350" className="w-full min-w-[640px] h-auto select-none">
          <defs>
            <linearGradient id="arch-line" x1="0%" y1="0%" x2="100%" y2="0%">
              <stop offset="0%" stopColor="#6366f1" stopOpacity="0.85" />
              <stop offset="100%" stopColor="#22d3ee" stopOpacity="0.85" />
            </linearGradient>
            <filter id="node-glow" x="-20%" y="-20%" width="140%" height="140%">
              <feGaussianBlur stdDeviation="5" result="blur" />
              <feComposite in="SourceGraphic" in2="blur" operator="over" />
            </filter>
          </defs>

          {[
            'M 250 175 C 310 175, 310 68, 365 68',
            'M 250 175 L 365 175',
            'M 250 175 C 310 175, 310 282, 365 282',
            'M 135 125 L 135 66 L 620 66',
            'M 135 225 L 135 316 L 620 316',
            'M 250 148 C 440 148, 520 148, 620 148',
            'M 250 202 C 440 202, 520 232, 620 232',
          ].map((d, idx) => (
            <g key={idx}>
              <path d={d} fill="none" stroke="rgba(148,163,184,0.22)" strokeWidth="1.6" />
              <motion.path
                d={d}
                fill="none"
                stroke="url(#arch-line)"
                strokeWidth="1.8"
                strokeDasharray="6 14"
                initial={{ strokeDashoffset: 40 }}
                animate={{ strokeDashoffset: 0 }}
                transition={{ duration: 2.2, repeat: Infinity, ease: 'linear', delay: idx * 0.12 }}
              />
            </g>
          ))}

          {(
            [
              { id: 'app', x: 20, y: 125, w: 230, h: 100 },
              { id: 'scene', x: 365, y: 26, w: 210, h: 84 },
              { id: 'video', x: 365, y: 133, w: 210, h: 84 },
              { id: 'web', x: 365, y: 240, w: 210, h: 84 },
              { id: 'system', x: 620, y: 26, w: 220, h: 72 },
              { id: 'steam', x: 620, y: 112, w: 220, h: 72 },
              { id: 'editor', x: 620, y: 198, w: 220, h: 72 },
              { id: 'sync', x: 620, y: 282, w: 220, h: 62 },
            ] as const
          ).map((box) => {
            const info = NODES[box.id];
            const active = selected === box.id;
            return (
              <g
                key={box.id}
                onClick={() => setSelected(box.id)}
                className="cursor-pointer"
              >
                <rect
                  x={box.x}
                  y={box.y}
                  width={box.w}
                  height={box.h}
                  rx="14"
                  fill={active ? 'rgba(99,102,241,0.16)' : 'rgba(15,23,42,0.58)'}
                  stroke={active ? info.color : 'rgba(148,163,184,0.22)'}
                  strokeWidth={active ? 2 : 1.1}
                />
                <circle cx={box.x + 18} cy={box.y + 24} r="4.5" fill={info.color} />
                <text
                  x={box.x + 31}
                  y={box.y + 28}
                  fill="#f1f5f9"
                  fontSize="13"
                  fontWeight="600"
                  fontFamily="var(--font-sans)"
                >
                  {info.title[locale]}
                </text>
                <text
                  x={box.x + 18}
                  y={box.y + (box.h > 80 ? 54 : 49)}
                  fill="#94a3b8"
                  fontSize="10.5"
                  fontFamily="var(--font-mono)"
                >
                  {info.subtitle}
                </text>
              </g>
            );
          })}
        </svg>
      </div>

      <motion.div
        key={current.id}
        initial={{ opacity: 0, y: 6 }}
        animate={{ opacity: 1, y: 0 }}
        transition={{ duration: 0.22 }}
        className="mt-4 p-4 rounded-xl border border-[var(--border-subtle)] bg-[var(--bg-elevated)]/70 flex flex-col sm:flex-row sm:items-center justify-between gap-3"
      >
        <div>
          <div className="flex items-center gap-2">
            <span
              className="w-2.5 h-2.5 rounded-full shrink-0"
              style={{ backgroundColor: current.color }}
            />
            <span className="text-sm font-semibold text-[var(--text-primary)]">
              {current.title[locale]}
            </span>
            <span className="text-[11px] font-mono text-[var(--text-muted)]">
              {current.subtitle}
            </span>
          </div>
          <p className="text-xs sm:text-sm text-[var(--text-secondary)] mt-1.5 leading-relaxed mb-0">
            {current.detail[locale]}
          </p>
        </div>
      </motion.div>
    </div>
  );
}
