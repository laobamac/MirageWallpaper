//
//  BuildPipelineDiagram.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { motion } from 'motion/react';
import type { Locale } from '../../i18n/config';

export default function BuildPipelineDiagram({ locale }: { locale: Locale }) {
  const steps = {
    'zh-cn': [
      { n: '01', t: '前置工具链', s: 'Xcode macOS 26 SDK · CMake ≥ 4.3.1 · llvm@22 · .NET 10' },
      { n: '02', t: './scripts/build_ffmpeg.sh', s: '构建纯解码器 FFmpeg 8.1.2 + VideoToolbox + dav1d' },
      { n: '03', t: './scripts/build_all.sh', s: '依次编译 Scene / Web / Video 渲染器与 SteamService' },
      { n: '04', t: 'Mirage/dist/Mirage.app', s: '嵌入三大渲染器、ScreenSaver、Extension 与登录项' },
    ],
    'zh-tw': [
      { n: '01', t: '前置工具鏈', s: 'Xcode macOS 26 SDK · CMake ≥ 4.3.1 · llvm@22 · .NET 10' },
      { n: '02', t: './scripts/build_ffmpeg.sh', s: '建置純解碼器 FFmpeg 8.1.2 + VideoToolbox + dav1d' },
      { n: '03', t: './scripts/build_all.sh', s: '依序編譯 Scene / Web / Video 渲染器與 SteamService' },
      { n: '04', t: 'Mirage/dist/Mirage.app', s: '嵌入三大渲染器、ScreenSaver、Extension 與登入項' },
    ],
    en: [
      { n: '01', t: 'Toolchain Prerequisites', s: 'Xcode macOS 26 SDK · CMake ≥ 4.3.1 · llvm@22 · .NET 10' },
      { n: '02', t: './scripts/build_ffmpeg.sh', s: 'Build decoder-only FFmpeg 8.1.2 + VideoToolbox + dav1d' },
      { n: '03', t: './scripts/build_all.sh', s: 'Compile Scene / Web / Video renderers & SteamService' },
      { n: '04', t: 'Mirage/dist/Mirage.app', s: 'Bundle renderers, ScreenSaver, Extension & Login Item' },
    ],
  }[locale];

  return (
    <div className="not-prose my-7 rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface)] p-5">
      <div className="text-xs font-mono uppercase tracking-wider text-emerald-400 mb-4">
        Build Dependency Graph · macOS Native
      </div>
      <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
        {steps.map((st, idx) => (
          <motion.div
            key={st.n}
            initial={{ opacity: 0, y: 8 }}
            whileInView={{ opacity: 1, y: 0 }}
            viewport={{ once: true }}
            transition={{ delay: idx * 0.08 }}
            className="p-4 rounded-xl border border-[var(--border-subtle)] bg-[var(--bg-elevated)]/65 flex items-start gap-3"
          >
            <span className="px-2 py-0.5 rounded-md font-mono text-xs font-semibold bg-emerald-500/15 text-emerald-400 border border-emerald-500/30">
              {st.n}
            </span>
            <div className="min-w-0">
              <div className="text-sm font-semibold text-[var(--text-primary)] font-mono truncate">{st.t}</div>
              <div className="text-xs text-[var(--text-secondary)] mt-1 leading-relaxed">{st.s}</div>
            </div>
          </motion.div>
        ))}
      </div>
    </div>
  );
}
