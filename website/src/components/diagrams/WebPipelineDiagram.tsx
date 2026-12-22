//
//  WebPipelineDiagram.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { motion } from 'motion/react';
import type { Locale } from '../../i18n/config';

export default function WebPipelineDiagram({ locale }: { locale: Locale }) {
  const bars = [14, 28, 42, 34, 54, 48, 30, 58, 40, 24, 46, 36, 22, 38, 50, 28];
  const labels = {
    'zh-cn': ['桌面鼠标透传', 'Core Audio + vDSP 64 频段 FFT', 'NowPlaying 媒体桥接', 'Live2D 兼容 & 网页信任边界'],
    'zh-tw': ['桌面滑鼠透傳', 'Core Audio + vDSP 64 頻段 FFT', 'NowPlaying 媒體橋接', 'Live2D 相容 & 網頁信任邊界'],
    en: ['Desktop Mouse Passthrough', 'Core Audio + vDSP 64-Band FFT', 'NowPlaying Media Bridge', 'Live2D Compat & Trust Gate'],
  }[locale];

  return (
    <div className="not-prose my-7 rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface)] p-5">
      <div className="flex items-center justify-between mb-4">
        <span className="text-xs font-mono uppercase tracking-wider text-violet-400">
          WebRenderer · Zero-Dependency Native WKWebView
        </span>
        <span className="text-[11px] font-mono text-[var(--text-muted)]">No CEF Bloat</span>
      </div>

      <svg viewBox="0 0 840 190" className="w-full h-auto">
        <rect x="16" y="16" width="380" height="158" rx="14" fill="rgba(15,23,42,0.78)" stroke="rgba(168,85,247,0.5)" strokeWidth="1.4" />
        <text x="34" y="44" fill="#e9d5ff" fontSize="13.5" fontWeight="650">Native WKWebView GPU Surface</text>
        <text x="34" y="64" fill="#94a3b8" fontSize="10.5" fontFamily="var(--font-mono)">WebKit Metal Compositor · Retina HiDPI</text>

        <g transform="translate(34, 90)">
          {bars.map((h, i) => (
            <motion.rect
              key={i}
              x={i * 21}
              y={64 - h}
              width="12"
              height={h}
              rx="3"
              fill="#a855f7"
              animate={{ height: [h * 0.45, h, h * 0.65], y: [64 - h * 0.45, 64 - h, 64 - h * 0.65] }}
              transition={{ duration: 1.4 + (i % 5) * 0.18, repeat: Infinity, ease: 'easeInOut' }}
            />
          ))}
        </g>

        {labels.map((lb, idx) => (
          <g key={idx}>
            <rect
              x="426"
              y={16 + idx * 41}
              width="398"
              height="33"
              rx="10"
              fill="rgba(168,85,247,0.12)"
              stroke="rgba(168,85,247,0.34)"
            />
            <circle cx="444" cy={32.5 + idx * 41} r="4" fill="#c084fc" />
            <text x="458" y={36.5 + idx * 41} fill="#f1f5f9" fontSize="12" fontWeight="500">
              {lb}
            </text>
          </g>
        ))}
      </svg>
    </div>
  );
}
