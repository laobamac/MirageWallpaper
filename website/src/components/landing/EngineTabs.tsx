//
//  EngineTabs.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { AnimatePresence, motion } from 'motion/react';
import { ArrowUpRight, Cpu, Film, Globe } from 'lucide-react';
import { useState } from 'react';
import { localePath, type Locale } from '../../i18n/config';

type EngineId = 'scene' | 'video' | 'web';

export default function EngineTabs({ locale }: { locale: Locale }) {
  const [active, setActive] = useState<EngineId>('scene');

  const data: Record<
    EngineId,
    {
      name: string;
      icon: typeof Cpu;
      accent: string;
      tagline: Record<Locale, string>;
      desc: Record<Locale, string>;
      specs: string[];
      binaries: string;
      video?: string;
      poster: string;
      wpTitle: string;
      wpAuthor: string;
      docSlug: string;
    }
  > = {
    scene: {
      name: 'SceneRenderer',
      icon: Cpu,
      accent: '#818cf8',
      tagline: {
        'zh-cn': 'C++20 Modules · Vulkan + MoltenVK + MetalFX 实时场景引擎',
        'zh-tw': 'C++20 Modules · Vulkan + MoltenVK + MetalFX 即時場景引擎',
        en: 'C++20 Modules · Vulkan + MoltenVK + MetalFX Real-Time Scene Engine',
      },
      desc: {
        'zh-cn': '专为交互式 2D/3D 场景壁纸原生重构，内置 QuickJS 脚本引擎、glslang、SPIRV-Reflect、Eigen 与 VMA；支持 MetalFX 超分、MSAA ×2/×4/×8、50%/75%/原生缩放与 Core Audio wavsen 音频响应。',
        'zh-tw': '專為互動式 2D/3D 場景桌布原生重構，內建 QuickJS 腳本引擎、glslang、SPIRV-Reflect、Eigen 與 VMA；支援 MetalFX 超分、MSAA ×2/×4/×8、50%/75%/原生縮放與 Core Audio wavsen 音訊響應。',
        en: 'Rebuilt natively for interactive 2D/3D scene wallpapers with QuickJS, glslang, SPIRV-Reflect, Eigen, and VMA; delivers MetalFX upscaling, MSAA ×2/×4/×8, 10–120 FPS, and Core Audio wavsen audio reactivity.',
      },
      specs: ['Vulkan + MoltenVK', 'MetalFX Upscaling', 'MSAA ×2 / ×4 / ×8', 'QuickJS + wavsen', '10–120 FPS'],
      binaries: 'SceneWallpaper · SceneScreenSaver · SceneBaker · SceneViewer',
      video: '/media/wallpapers/mafei-huangquan.mp4',
      poster: '/media/wallpapers/mafei-huangquan.jpg',
      wpTitle: '麻匪 NIXEU 黄泉 (SceneBaker 实机烘焙)',
      wpAuthor: 'Hope麻匪 · NIXEU',
      docSlug: '/docs/engines/scene-renderer',
    },
    video: {
      name: 'VideoRenderer',
      icon: Film,
      accent: '#22d3ee',
      tagline: {
        'zh-cn': 'AVFoundation + VideoToolbox 全系硬解 · 定制纯解码器 FFmpeg 8.1.2',
        'zh-tw': 'AVFoundation + VideoToolbox 全系硬解 · 客製純解碼器 FFmpeg 8.1.2',
        en: 'AVFoundation + Full VideoToolbox HWAccel · Custom Decoder-Only FFmpeg 8.1.2',
      },
      desc: {
        'zh-cn': '优先走原生 AVFoundation 与 VideoToolbox 硬解（H.264 / HEVC / VP9 / AV1 / MPEG-2 / MPEG-4 / ProRes），遇非标准封装自动回退至定制 FFmpeg 8.1.2 + dav1d 转码，支持磁盘/内存双加载与无缝循环。',
        'zh-tw': '優先走原生 AVFoundation 與 VideoToolbox 硬解（H.264 / HEVC / VP9 / AV1 / MPEG-2 / MPEG-4 / ProRes），遇非標準封裝自動回退至客製 FFmpeg 8.1.2 + dav1d 轉碼，支援磁碟/記憶體雙載入與無縫循環。',
        en: 'Hardware-decodes H.264, HEVC, VP9, AV1, MPEG-2/4, and ProRes via VideoToolbox with automatic custom FFmpeg 8.1.2 + dav1d fallback, disk/memory load modes, color controls, and gapless loops.',
      },
      specs: ['VideoToolbox HWAccel', 'FFmpeg 8.1.2 + dav1d', 'Disk / Memory Load', 'Color & Fill Tuning', 'Gapless Loop'],
      binaries: 'VideoWallpaper · VideoBaker · VideoViewer',
      video: '/media/wallpapers/taibusi-video.mp4',
      poster: '/media/wallpapers/taibusi-video.jpg',
      wpTitle: '太卜司夏日派对',
      wpAuthor: '夜来枫羽生',
      docSlug: '/docs/engines/video-renderer',
    },
    web: {
      name: 'WebRenderer',
      icon: Globe,
      accent: '#c084fc',
      tagline: {
        'zh-cn': '零外部依赖原生 WKWebView · 无重型 CEF 负担',
        'zh-tw': '零外部相依原生 WKWebView · 無重型 CEF 負擔',
        en: 'Zero-Dependency Native WKWebView · No Heavy CEF Overhead',
      },
      desc: {
        'zh-cn': '直接利用系统 WebKit Metal 合成管线渲染高 DPI 网页与交互壁纸，内置桌面鼠标事件透传、Live2D / Spine 兼容、Core Audio + vDSP 64 频段实时频谱、NowPlaying 媒体信息桥接与网页信任安全机制。',
        'zh-tw': '直接利用系統 WebKit Metal 合成管線渲染高 DPI 網頁與互動桌布，內建桌面滑鼠事件透傳、Live2D / Spine 相容、Core Audio + vDSP 64 頻段即時頻譜、NowPlaying 媒體資訊橋接與網頁信任安全機制。',
        en: 'Uses native WebKit GPU compositing for crisp HiDPI rendering with desktop mouse passthrough, Live2D / Spine compatibility, Core Audio + vDSP 64-band FFT spectrum, NowPlaying bridge, and trust gates.',
      },
      specs: ['Native WKWebView', 'vDSP 64-Band FFT', 'Mouse Passthrough', 'Live2D / Spine', 'NowPlaying Bridge'],
      binaries: 'WebWallpaper · WebScreenSaver · WebBaker · WebViewer',
      video: '/media/wallpapers/nikke-dreamlake-web.mp4',
      poster: '/media/wallpapers/nikke-dreamlake-web.jpg',
      wpTitle: 'NIKKE 莉贝雷利奥：梦境湖 (Baked)',
      wpAuthor: 'kfimo',
      docSlug: '/docs/engines/web-renderer',
    },
  };

  const current = data[active];
  const readMore =
    locale === 'en' ? 'Read engine architecture' : locale === 'zh-tw' ? '閱讀引擎架構文件' : '阅读引擎架构文档';

  return (
    <div className="space-y-6">
      <div className="inline-flex flex-wrap p-1.5 rounded-2xl border border-[var(--border-subtle)] bg-[var(--bg-surface)] gap-1">
        {(['scene', 'video', 'web'] as const).map((id) => {
          const item = data[id];
          const Icon = item.icon;
          const isSelected = active === id;
          return (
            <button
              key={id}
              type="button"
              onClick={() => setActive(id)}
              className={`relative px-4 py-2.5 rounded-xl text-sm font-semibold flex items-center gap-2 transition cursor-pointer ${
                isSelected ? 'text-[var(--text-primary)]' : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)]'
              }`}
            >
              {isSelected && (
                <motion.span
                  layoutId="engine-tab-pill"
                  transition={{ type: 'spring', stiffness: 420, damping: 32 }}
                  className="absolute inset-0 rounded-xl bg-[var(--accent-soft)] border border-[var(--border-strong)]"
                />
              )}
              <Icon className="relative z-10 w-4 h-4" style={{ color: isSelected ? item.accent : undefined }} />
              <span className="relative z-10">{item.name}</span>
            </button>
          );
        })}
      </div>

      <AnimatePresence mode="wait">
        <motion.div
          key={active}
          initial={{ opacity: 0, y: 10 }}
          animate={{ opacity: 1, y: 0 }}
          exit={{ opacity: 0, y: -8 }}
          transition={{ duration: 0.24, ease: [0.22, 1, 0.36, 1] }}
          className="grid grid-cols-1 lg:grid-cols-12 gap-6 p-5 sm:p-7 rounded-3xl border border-[var(--border-strong)] bg-[var(--bg-surface)]"
        >
          <div className="lg:col-span-6 flex flex-col justify-between gap-5">
            <div>
              <div className="text-xs font-mono uppercase tracking-wider mb-2" style={{ color: current.accent }}>
                {current.tagline[locale]}
              </div>
              <h3 className="text-2xl font-bold tracking-tight text-[var(--text-primary)] mb-3">
                {current.name}
              </h3>
              <p className="text-sm sm:text-[15px] text-[var(--text-secondary)] leading-relaxed">
                {current.desc[locale]}
              </p>

              <div className="flex flex-wrap gap-2 mt-5">
                {current.specs.map((spec) => (
                  <span
                    key={spec}
                    className="px-2.5 py-1 rounded-lg text-xs font-mono border border-[var(--border-subtle)] bg-[var(--bg-elevated)] text-[var(--text-primary)]"
                  >
                    {spec}
                  </span>
                ))}
              </div>
            </div>

            <div className="pt-4 border-t border-[var(--border-subtle)] flex flex-col sm:flex-row sm:items-center justify-between gap-3">
              <div className="text-xs font-mono text-[var(--text-muted)] truncate">
                {current.binaries}
              </div>
              <a
                href={localePath(locale, current.docSlug)}
                className="inline-flex items-center gap-1 text-xs font-semibold text-[var(--accent)] hover:underline shrink-0"
              >
                <span>{readMore}</span>
                <ArrowUpRight className="w-3.5 h-3.5" />
              </a>
            </div>
          </div>

          <div className="lg:col-span-6">
            <div className="relative aspect-video rounded-2xl overflow-hidden border border-[var(--border-strong)] bg-[#050811] shadow-2xl">
              {current.video ? (
                <video
                  key={current.video}
                  src={current.video}
                  poster={current.poster}
                  autoPlay
                  muted
                  loop
                  playsInline
                  className="w-full h-full object-cover"
                />
              ) : (
                <img
                  src={current.poster}
                  alt={current.wpTitle}
                  className="w-full h-full object-cover"
                />
              )}
              <div className="absolute bottom-3 left-3 right-3 flex items-center justify-between px-3 py-1.5 rounded-xl bg-black/65 backdrop-blur-md border border-white/10 text-xs text-slate-200">
                <span className="font-medium truncate">{current.wpTitle}</span>
                <span className="font-mono text-[11px] text-cyan-300 shrink-0">by {current.wpAuthor}</span>
              </div>
            </div>
          </div>
        </motion.div>
      </AnimatePresence>
    </div>
  );
}
