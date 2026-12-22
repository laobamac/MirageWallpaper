//
//  MobileConvertDiagram.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { motion } from 'motion/react';
import type { Locale } from '../../i18n/config';

export default function MobileConvertDiagram({ locale }: { locale: Locale }) {
  const txt = {
    'zh-cn': {
      badge: 'Dual Cross-Device Transport',
      syncTitle: 'Mirage Sync v2 (MRGSYNC1)',
      syncSub: 'Bonjour _mirage-sync._tcp · SPAKE2 / ECDH-P256 · AES-GCM · 256 KB 分块断点续传',
      weTitle: 'WE Android 兼容 (.mpkg)',
      weSub: 'C++20 SceneMobileConverter 着色器重写 + 纹理转码 / 预渲染烘焙 · 组播 PIN 直传',
    },
    'zh-tw': {
      badge: 'Dual Cross-Device Transport',
      syncTitle: 'Mirage Sync v2 (MRGSYNC1)',
      syncSub: 'Bonjour _mirage-sync._tcp · SPAKE2 / ECDH-P256 · AES-GCM · 256 KB 分塊斷點續傳',
      weTitle: 'WE Android 相容 (.mpkg)',
      weSub: 'C++20 SceneMobileConverter 著色器重寫 + 紋理轉碼 / 預渲染烘焙 · 組播 PIN 直傳',
    },
    en: {
      badge: 'Dual Cross-Device Transport',
      syncTitle: 'Mirage Sync v2 (MRGSYNC1)',
      syncSub: 'Bonjour _mirage-sync._tcp · SPAKE2 / ECDH-P256 · AES-GCM · 256 KB Resumable Chunks',
      weTitle: 'WE Android Compat (.mpkg)',
      weSub: 'C++20 SceneMobileConverter Shader Rewrite + Texture Transcode / Pre-Bake · Multicast PIN',
    },
  }[locale];

  return (
    <div className="not-prose my-7 rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface)] p-5">
      <div className="text-xs font-mono uppercase tracking-wider text-pink-400 mb-4">{txt.badge}</div>
      <svg viewBox="0 0 840 200" className="w-full h-auto">
        <rect x="16" y="56" width="160" height="88" rx="14" fill="rgba(15,23,42,0.8)" stroke="#6366f1" strokeWidth="1.5" />
        <text x="96" y="94" textAnchor="middle" fill="#f8fafc" fontSize="13.5" fontWeight="650">Mirage macOS</text>
        <text x="96" y="116" textAnchor="middle" fill="#94a3b8" fontSize="10" fontFamily="var(--font-mono)">Scene · Web · Video</text>

        <motion.path
          d="M 176 84 C 228 84, 232 50, 280 50"
          fill="none"
          stroke="#22d3ee"
          strokeWidth="2"
          strokeDasharray="6 6"
          animate={{ strokeDashoffset: [24, 0] }}
          transition={{ duration: 1.5, repeat: Infinity, ease: 'linear' }}
        />
        <motion.path
          d="M 176 116 C 228 116, 232 150, 280 150"
          fill="none"
          stroke="#ec4899"
          strokeWidth="2"
          strokeDasharray="6 6"
          animate={{ strokeDashoffset: [24, 0] }}
          transition={{ duration: 1.9, repeat: Infinity, ease: 'linear' }}
        />

        <rect x="280" y="14" width="544" height="74" rx="14" fill="rgba(34,211,238,0.12)" stroke="#22d3ee" strokeWidth="1.3" />
        <text x="300" y="42" fill="#67e8f9" fontSize="13" fontWeight="650">{txt.syncTitle}</text>
        <text x="300" y="66" fill="#cbd5e1" fontSize="10.5" fontFamily="var(--font-mono)">{txt.syncSub}</text>

        <rect x="280" y="112" width="544" height="74" rx="14" fill="rgba(236,72,153,0.12)" stroke="#ec4899" strokeWidth="1.3" />
        <text x="300" y="140" fill="#f9a8d4" fontSize="13" fontWeight="650">{txt.weTitle}</text>
        <text x="300" y="164" fill="#cbd5e1" fontSize="10.5" fontFamily="var(--font-mono)">{txt.weSub}</text>
      </svg>
    </div>
  );
}
