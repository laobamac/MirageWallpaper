//
//  NotchMultiDisplayDiagram.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { useState } from 'react';
import type { Locale } from '../../i18n/config';

export default function NotchMultiDisplayDiagram({ locale }: { locale: Locale }) {
  const [notchMask, setNotchMask] = useState(true);

  const label = {
    'zh-cn': {
      title: '多显示器独立调度 & 刘海遮罩',
      toggleOn: '刘海遮罩已开启 (DesktopWallpaperNotchMask)',
      toggleOff: '点击预览刘海顶部遮罩效果',
      main: '外接 5K 显示器 · SceneRenderer',
      macbook: 'MacBook 内建屏 · VideoRenderer',
    },
    'zh-tw': {
      title: '多螢幕獨立調度 & 瀏海遮罩',
      toggleOn: '瀏海遮罩已開啟 (DesktopWallpaperNotchMask)',
      toggleOff: '點擊預覽瀏海頂部遮罩效果',
      main: '外接 5K 螢幕 · SceneRenderer',
      macbook: 'MacBook 內建螢幕 · VideoRenderer',
    },
    en: {
      title: 'Multi-Display Routing & Notch Mask',
      toggleOn: 'Notch Mask Active (DesktopWallpaperNotchMask)',
      toggleOff: 'Toggle Top Notch Mask Preview',
      main: 'External 5K Display · SceneRenderer',
      macbook: 'MacBook Built-in · VideoRenderer',
    },
  }[locale];

  return (
    <div className="not-prose my-7 rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface)] p-5">
      <div className="flex flex-wrap items-center justify-between gap-3 mb-4">
        <span className="text-xs font-mono uppercase tracking-wider text-[var(--accent)]">
          {label.title}
        </span>
        <button
          type="button"
          onClick={() => setNotchMask((v) => !v)}
          className={`px-3 py-1 rounded-lg text-xs font-medium border transition cursor-pointer ${
            notchMask
              ? 'bg-indigo-500/20 border-indigo-400/50 text-indigo-300'
              : 'border-[var(--border-subtle)] text-[var(--text-secondary)] hover:text-[var(--text-primary)]'
          }`}
        >
          {notchMask ? label.toggleOn : label.toggleOff}
        </button>
      </div>

      <svg viewBox="0 0 820 270" className="w-full h-auto rounded-xl bg-[#060913] border border-[var(--border-subtle)]">
        <defs>
          <linearGradient id="disp-a" x1="0%" y1="0%" x2="100%" y2="100%">
            <stop offset="0%" stopColor="#312e81" />
            <stop offset="55%" stopColor="#0f172a" />
            <stop offset="100%" stopColor="#164e63" />
          </linearGradient>
          <linearGradient id="disp-b" x1="0%" y1="0%" x2="100%" y2="100%">
            <stop offset="0%" stopColor="#1e1b4b" />
            <stop offset="50%" stopColor="#0e7490" />
            <stop offset="100%" stopColor="#4c1d95" />
          </linearGradient>
        </defs>

        <rect x="28" y="24" width="420" height="214" rx="14" fill="#0f172a" stroke="#334155" strokeWidth="2" />
        <rect x="38" y="34" width="400" height="194" rx="8" fill="url(#disp-a)" />
        <rect x="38" y="34" width="400" height="18" rx="4" fill="rgba(0,0,0,0.45)" />
        <circle cx="238" cy="132" r="46" fill="none" stroke="#818cf8" strokeWidth="1.5" strokeDasharray="5 5" />
        <circle cx="238" cy="132" r="18" fill="#22d3ee" opacity="0.35" />
        <text x="238" y="208" textAnchor="middle" fill="#cbd5e1" fontSize="12" fontFamily="var(--font-mono)">
          {label.main}
        </text>
        <rect x="208" y="238" width="60" height="10" rx="3" fill="#334155" />

        <rect x="492" y="54" width="300" height="178" rx="12" fill="#0f172a" stroke="#334155" strokeWidth="2" />
        <rect x="502" y="64" width="280" height="158" rx="6" fill="url(#disp-b)" />
        <rect
          x="502"
          y="64"
          width="280"
          height="20"
          rx="4"
          fill={notchMask ? '#000000' : 'rgba(255,255,255,0.14)'}
          style={{ transition: 'fill 0.3s ease' }}
        />
        <path d="M 616 64 L 668 64 L 664 78 Q 663 82 658 82 L 626 82 Q 621 82 620 78 Z" fill="#020617" />
        <circle cx="642" cy="73" r="2.2" fill="#1e293b" />
        <text x="514" y="77" fill="#e2e8f0" fontSize="8.5" fontFamily="var(--font-mono)">
          Mirage · 60 FPS
        </text>
        <text x="726" y="77" fill="#e2e8f0" fontSize="8.5" fontFamily="var(--font-mono)">
          100%
        </text>
        <text x="642" y="204" textAnchor="middle" fill="#cbd5e1" fontSize="11.5" fontFamily="var(--font-mono)">
          {label.macbook}
        </text>
        <rect x="478" y="232" width="328" height="10" rx="5" fill="#475569" />
      </svg>
    </div>
  );
}
