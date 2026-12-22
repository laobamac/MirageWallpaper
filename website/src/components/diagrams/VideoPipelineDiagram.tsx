//
//  VideoPipelineDiagram.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { motion } from 'motion/react';
import type { Locale } from '../../i18n/config';

export default function VideoPipelineDiagram({ locale }: { locale: Locale }) {
  const txt = {
    'zh-cn': {
      in: '输入视频容器',
      fast: 'AVFoundation 原生快路径',
      fb: 'FFmpeg 8.1.2 + dav1d 回退路径',
      out: '无缝循环合成输出',
    },
    'zh-tw': {
      in: '輸入影片容器',
      fast: 'AVFoundation 原生快路徑',
      fb: 'FFmpeg 8.1.2 + dav1d 回退路徑',
      out: '無縫循環合成輸出',
    },
    en: {
      in: 'Video Media Input',
      fast: 'AVFoundation Direct Fast Path',
      fb: 'FFmpeg 8.1.2 + dav1d Fallback',
      out: 'Seamless Loop Presentation',
    },
  }[locale];

  return (
    <div className="not-prose my-7 rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface)] p-5">
      <div className="flex items-center justify-between mb-4">
        <span className="text-xs font-mono uppercase tracking-wider text-cyan-400">
          VideoRenderer · VideoToolbox + Custom Decoder-Only FFmpeg 8.1.2
        </span>
        <span className="text-[11px] font-mono text-[var(--text-muted)]">Disk / Memory Dual Load</span>
      </div>

      <svg viewBox="0 0 840 215" className="w-full h-auto">
        <motion.path
          d="M 192 105 C 235 105, 240 56, 286 56"
          fill="none"
          stroke="#22d3ee"
          strokeWidth="2"
          strokeDasharray="6 6"
          animate={{ strokeDashoffset: [24, 0] }}
          transition={{ duration: 1.8, repeat: Infinity, ease: 'linear' }}
        />
        <motion.path
          d="M 192 105 C 235 105, 240 156, 286 156"
          fill="none"
          stroke="#a855f7"
          strokeWidth="2"
          strokeDasharray="6 6"
          animate={{ strokeDashoffset: [24, 0] }}
          transition={{ duration: 2.1, repeat: Infinity, ease: 'linear' }}
        />
        <motion.path
          d="M 556 56 C 600 56, 606 105, 648 105"
          fill="none"
          stroke="#22d3ee"
          strokeWidth="2"
          strokeDasharray="6 6"
          animate={{ strokeDashoffset: [24, 0] }}
          transition={{ duration: 1.8, repeat: Infinity, ease: 'linear' }}
        />
        <motion.path
          d="M 556 156 C 600 156, 606 105, 648 105"
          fill="none"
          stroke="#a855f7"
          strokeWidth="2"
          strokeDasharray="6 6"
          animate={{ strokeDashoffset: [24, 0] }}
          transition={{ duration: 2.1, repeat: Infinity, ease: 'linear' }}
        />

        <rect x="16" y="64" width="176" height="82" rx="14" fill="rgba(15,23,42,0.75)" stroke="rgba(148,163,184,0.35)" />
        <text x="30" y="96" fill="#f8fafc" fontSize="13" fontWeight="650">{txt.in}</text>
        <text x="30" y="120" fill="#94a3b8" fontSize="10" fontFamily="var(--font-mono)">MP4 · MOV · MKV · WebM</text>

        <rect x="286" y="16" width="270" height="80" rx="14" fill="rgba(8,145,178,0.16)" stroke="#22d3ee" strokeWidth="1.4" />
        <text x="302" y="46" fill="#67e8f9" fontSize="12.5" fontWeight="650">{txt.fast}</text>
        <text x="302" y="70" fill="#cbd5e1" fontSize="10" fontFamily="var(--font-mono)">H.264 · HEVC · ProRes · VideoToolbox</text>

        <rect x="286" y="116" width="270" height="80" rx="14" fill="rgba(168,85,247,0.14)" stroke="#a855f7" strokeWidth="1.4" />
        <text x="302" y="146" fill="#d8b4fe" fontSize="12.5" fontWeight="650">{txt.fb}</text>
        <text x="302" y="170" fill="#cbd5e1" fontSize="10" fontFamily="var(--font-mono)">VP9 · AV1 (dav1d) · MPEG-2/4 · Auto Transcode</text>

        <rect x="648" y="64" width="176" height="82" rx="14" fill="rgba(15,23,42,0.75)" stroke="#22d3ee" />
        <text x="662" y="96" fill="#f8fafc" fontSize="12.5" fontWeight="650">{txt.out}</text>
        <text x="662" y="120" fill="#94a3b8" fontSize="10" fontFamily="var(--font-mono)">Fill · Color · 0-Gap Loop</text>
      </svg>
    </div>
  );
}
