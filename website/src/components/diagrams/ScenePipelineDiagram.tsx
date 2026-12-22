//
//  ScenePipelineDiagram.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { motion } from 'motion/react';
import type { Locale } from '../../i18n/config';

export default function ScenePipelineDiagram({ locale }: { locale: Locale }) {
  const stages = {
    'zh-cn': [
      { top: 'scene.pkg 解析', sub: 'TEX / JSON / GLSL' },
      { top: '着色器与脚本', sub: 'glslang · SPIRV-Reflect · QuickJS' },
      { top: 'Vulkan 渲染管线', sub: 'VMA · Eigen · MSAA ×2/4/8' },
      { top: 'Metal 原生输出', sub: 'MoltenVK · MetalFX 超分' },
    ],
    'zh-tw': [
      { top: 'scene.pkg 解析', sub: 'TEX / JSON / GLSL' },
      { top: '著色器與腳本', sub: 'glslang · SPIRV-Reflect · QuickJS' },
      { top: 'Vulkan 渲染管線', sub: 'VMA · Eigen · MSAA ×2/4/8' },
      { top: 'Metal 原生輸出', sub: 'MoltenVK · MetalFX 超分' },
    ],
    en: [
      { top: 'scene.pkg Loader', sub: 'TEX / JSON / GLSL' },
      { top: 'Shaders & Scripts', sub: 'glslang · SPIRV-Reflect · QuickJS' },
      { top: 'Vulkan Frame Graph', sub: 'VMA · Eigen · MSAA ×2/4/8' },
      { top: 'Metal Presentation', sub: 'MoltenVK · MetalFX Upscale' },
    ],
  }[locale];

  return (
    <div className="not-prose my-7 rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface)] p-5">
      <div className="flex items-center justify-between mb-4">
        <span className="text-xs font-mono uppercase tracking-wider text-indigo-400">
          SceneRenderer · C++20 Modules GPU Pipeline
        </span>
        <span className="text-[11px] font-mono text-[var(--text-muted)]">
          10–120 FPS · Core Audio wavsen
        </span>
      </div>

      <svg viewBox="0 0 840 175" className="w-full h-auto">
        {stages.map((st, idx) => {
          const x = 14 + idx * 208;
          return (
            <g key={idx}>
              {idx < stages.length - 1 && (
                <motion.line
                  x1={x + 186}
                  y1={76}
                  x2={x + 208}
                  y2={76}
                  stroke="#818cf8"
                  strokeWidth="2.2"
                  strokeDasharray="5 5"
                  animate={{ strokeDashoffset: [20, 0] }}
                  transition={{ duration: 1.4, repeat: Infinity, ease: 'linear' }}
                />
              )}
              <rect
                x={x}
                y={22}
                width={186}
                height={108}
                rx="14"
                fill="rgba(15,23,42,0.72)"
                stroke="rgba(129,140,248,0.45)"
                strokeWidth="1.4"
              />
              <text x={x + 14} y={48} fill="#818cf8" fontSize="10.5" fontFamily="var(--font-mono)">
                STAGE 0{idx + 1}
              </text>
              <text x={x + 14} y={76} fill="#f8fafc" fontSize="13.5" fontWeight="650" fontFamily="var(--font-sans)">
                {st.top}
              </text>
              <text x={x + 14} y={103} fill="#94a3b8" fontSize="10" fontFamily="var(--font-mono)">
                {st.sub}
              </text>
            </g>
          );
        })}

        <rect x="14" y="144" width="812" height="24" rx="8" fill="rgba(99,102,241,0.14)" stroke="rgba(99,102,241,0.35)" />
        <text x="420" y="160" textAnchor="middle" fill="#c7d2fe" fontSize="10.5" fontFamily="var(--font-mono)">
          Binaries: SceneWallpaper · SceneScreenSaver · SceneBaker · SceneViewer
        </text>
      </svg>
    </div>
  );
}
