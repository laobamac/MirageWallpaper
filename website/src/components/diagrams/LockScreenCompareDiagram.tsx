//
//  LockScreenCompareDiagram.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { motion } from 'motion/react';
import { useState } from 'react';
import type { Locale } from '../../i18n/config';

export default function LockScreenCompareDiagram({ locale }: { locale: Locale }) {
  const [mode, setMode] = useState<'A' | 'B'>('A');

  const copy = {
    'zh-cn': {
      aTitle: '方案 A · 系统壁纸扩展',
      bTitle: '方案 B · 锁屏槽位接管',
      aOs: 'macOS 26+',
      bOs: 'macOS 14.2+',
      aSteps: ['Mirage.app 同步配置', 'WallpaperExtensionRegistry', 'MirageWallpaperExtension.appex', '系统锁屏原生渲染'],
      bSteps: ['Mirage.app 监听锁屏事件', '接管系统墙纸槽位', 'MirageDynamicLockScreen.saver', '解锁后自动还原槽位'],
      noteA: '基于系统壁纸扩展接口实现，与系统锁屏原生融合；随 macOS 未来更新可能变动。',
      noteB: '通过独立 Mirage 屏保组件在锁屏时临时接管系统墙纸槽位并在解锁后自动恢复，兼容 macOS 14.2 及以上。',
    },
    'zh-tw': {
      aTitle: '方案 A · 系統桌布擴充',
      bTitle: '方案 B · 鎖屏槽位接管',
      aOs: 'macOS 26+',
      bOs: 'macOS 14.2+',
      aSteps: ['Mirage.app 同步設定', 'WallpaperExtensionRegistry', 'MirageWallpaperExtension.appex', '系統鎖屏原生渲染'],
      bSteps: ['Mirage.app 監聽鎖屏事件', '接管系統桌布槽位', 'MirageDynamicLockScreen.saver', '解鎖後自動還原槽位'],
      noteA: '基於系統桌布擴充介面實作，與系統鎖屏原生融合；隨 macOS 未來更新可能變動。',
      noteB: '透過獨立 Mirage 螢幕保護元件於鎖屏時暫時接管系統桌布槽位並在解鎖後自動恢復，相容 macOS 14.2 以上。',
    },
    en: {
      aTitle: 'Scheme A · Wallpaper Extension',
      bTitle: 'Scheme B · ScreenSaver Slot',
      aOs: 'macOS 26+',
      bOs: 'macOS 14.2+',
      aSteps: ['Mirage.app Sync Config', 'WallpaperExtensionRegistry', 'MirageWallpaperExtension.appex', 'Native Lock Screen Render'],
      bSteps: ['Mirage.app Lock Observer', 'Take Over Wallpaper Slot', 'MirageDynamicLockScreen.saver', 'Auto Restore on Unlock'],
      noteA: 'Built on the macOS 26+ system wallpaper extension interface for seamless integration; subject to future OS changes.',
      noteB: 'Temporarily assigns MirageDynamicLockScreen.saver during lock and restores the slot upon unlock; works on macOS 14.2+.',
    },
  }[locale];

  const steps = mode === 'A' ? copy.aSteps : copy.bSteps;
  const accent = mode === 'A' ? '#6366f1' : '#22d3ee';

  return (
    <div className="not-prose my-7 rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface)] p-5">
      <div className="flex flex-wrap items-center justify-between gap-3 mb-5">
        <div className="inline-flex p-1 rounded-xl bg-[var(--bg-elevated)] border border-[var(--border-subtle)]">
          <button
            type="button"
            onClick={() => setMode('A')}
            className={`px-3.5 py-1.5 rounded-lg text-xs font-semibold transition cursor-pointer ${
              mode === 'A' ? 'bg-indigo-500 text-white shadow' : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)]'
            }`}
          >
            {copy.aTitle} ({copy.aOs})
          </button>
          <button
            type="button"
            onClick={() => setMode('B')}
            className={`px-3.5 py-1.5 rounded-lg text-xs font-semibold transition cursor-pointer ${
              mode === 'B' ? 'bg-cyan-500 text-slate-950 shadow' : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)]'
            }`}
          >
            {copy.bTitle} ({copy.bOs})
          </button>
        </div>
        <span className="text-xs font-mono text-[var(--text-muted)]">
          Scene · Web · Video · Follow Desktop
        </span>
      </div>

      <svg viewBox="0 0 820 150" className="w-full h-auto">
        {steps.map((step, i) => {
          const x = 16 + i * 202;
          return (
            <g key={`${mode}-${i}`}>
              {i < steps.length - 1 && (
                <motion.line
                  x1={x + 178}
                  y1={75}
                  x2={x + 202}
                  y2={75}
                  stroke={accent}
                  strokeWidth="2"
                  strokeDasharray="4 4"
                  initial={{ strokeDashoffset: 16 }}
                  animate={{ strokeDashoffset: 0 }}
                  transition={{ duration: 1.2, repeat: Infinity, ease: 'linear' }}
                />
              )}
              <motion.rect
                x={x}
                y={30}
                width={178}
                height={90}
                rx="14"
                fill="rgba(15,23,42,0.72)"
                stroke={accent}
                strokeOpacity={0.55}
                strokeWidth="1.4"
                initial={{ opacity: 0.4, y: 6 }}
                animate={{ opacity: 1, y: 0 }}
                transition={{ delay: i * 0.06 }}
              />
              <text x={x + 14} y={54} fill={accent} fontSize="10.5" fontFamily="var(--font-mono)" fontWeight="600">
                0{i + 1}
              </text>
              <text x={x + 14} y={82} fill="#f1f5f9" fontSize="11.5" fontWeight="600" fontFamily="var(--font-sans)">
                {step}
              </text>
            </g>
          );
        })}
      </svg>

      <p className="text-xs sm:text-sm text-[var(--text-secondary)] mt-3 mb-0 leading-relaxed">
        {mode === 'A' ? copy.noteA : copy.noteB}
      </p>
    </div>
  );
}
