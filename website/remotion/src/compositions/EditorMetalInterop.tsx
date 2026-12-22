//
//  EditorMetalInterop.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { AbsoluteFill, Img, staticFile, useCurrentFrame } from 'remotion';

const STAGES = [
  { title: 'WE Editor x64', sub: 'Version 2.8.42 · D3D11', color: '#f59e0b' },
  { title: 'ARM64 Wine + FEX', sub: 'No Rosetta · High-Addr', color: '#fb923c' },
  { title: 'DXVK → MoltenVK', sub: 'D3D11 → Vulkan → Metal', color: '#6366f1' },
  { title: 'D3D11MetalInterop', sub: 'Shared GPU Texture', color: '#22d3ee' },
  { title: 'NativeCompositor', sub: 'Metal Async Present', color: '#10b981' },
];

export const EditorMetalInterop = () => {
  const frame = useCurrentFrame();
  const t = (frame % 300) / 300;
  const activeStage = Math.floor(t * STAGES.length) % STAGES.length;

  return (
    <AbsoluteFill
      style={{
        background: 'radial-gradient(circle at 75% 15%, #1e1635 0%, #05070d 72%)',
        fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif',
        color: '#f8fafc',
        padding: 48,
        justifyContent: 'space-between',
      }}
    >
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 18 }}>
          <Img src={staticFile('images/mirage-editor-icon.png')} style={{ width: 62, height: 62, borderRadius: 16 }} />
          <div>
            <div style={{ fontSize: 12.5, fontFamily: 'ui-monospace, Menlo, monospace', color: '#f59e0b', letterSpacing: 1.4 }}>
              MIRAGE EDITOR · APPLE SILICON NATIVE PIPELINE
            </div>
            <div style={{ fontSize: 30, fontWeight: 750, marginTop: 2 }}>
              Zero-Copy D3D11 → Metal Shared Texture
            </div>
          </div>
        </div>
        <div
          style={{
            padding: '8px 14px',
            borderRadius: 12,
            border: '1px solid rgba(245,158,11,0.35)',
            background: 'rgba(245,158,11,0.12)',
            fontFamily: 'ui-monospace, Menlo, monospace',
            fontSize: 12,
            color: '#fcd34d',
          }}
        >
          --launch-ticket Verified
        </div>
      </div>

      <div style={{ display: 'flex', alignItems: 'center', gap: 14, marginTop: 10 }}>
        {STAGES.map((st, idx) => {
          const active = idx === activeStage;
          return (
            <div
              key={st.title}
              style={{
                flex: 1,
                height: 196,
                borderRadius: 18,
                padding: 18,
                background: active ? `${st.color}20` : 'rgba(12,17,32,0.78)',
                border: `1.5px solid ${active ? st.color : 'rgba(148,163,184,0.18)'}`,
                display: 'flex',
                flexDirection: 'column',
                justifyContent: 'space-between',
                transform: `translateY(${active ? -8 : 0}px)`,
              }}
            >
              <div style={{ fontSize: 11.5, fontFamily: 'ui-monospace, Menlo, monospace', color: st.color }}>
                STEP 0{idx + 1}
              </div>
              <div>
                <div style={{ fontSize: 18, fontWeight: 720, lineHeight: 1.25 }}>{st.title}</div>
                <div style={{ fontSize: 12, color: '#94a3b8', marginTop: 8, fontFamily: 'ui-monospace, Menlo, monospace' }}>
                  {st.sub}
                </div>
              </div>
              <div style={{ height: 4, borderRadius: 99, background: active ? st.color : 'rgba(148,163,184,0.2)' }} />
            </div>
          );
        })}
      </div>

      <div
        style={{
          display: 'grid',
          gridTemplateColumns: '1fr 1fr 1fr',
          gap: 16,
          padding: 18,
          borderRadius: 18,
          background: 'rgba(12, 17, 32, 0.8)',
          border: '1px solid rgba(148,163,184,0.16)',
          fontSize: 13,
        }}
      >
        <div>
          <div style={{ color: '#22d3ee', fontFamily: 'ui-monospace, Menlo, monospace', fontSize: 11 }}>SHADER OPTIMIZER</div>
          <div style={{ marginTop: 4, color: '#e2e8f0' }}>Read-only 64-band FFT direct cbuffer access</div>
        </div>
        <div>
          <div style={{ color: '#a855f7', fontFamily: 'ui-monospace, Menlo, monospace', fontSize: 11 }}>CORE AUDIO TAPS</div>
          <div style={{ marginTop: 4, color: '#e2e8f0' }}>Private tap capture on macOS 14.2+ without recording</div>
        </div>
        <div>
          <div style={{ color: '#10b981', fontFamily: 'ui-monospace, Menlo, monospace', fontSize: 11 }}>ON-DEMAND RUNTIME</div>
          <div style={{ marginTop: 4, color: '#e2e8f0' }}>16-chunk Steam CDN · Main Mirage.app &lt; 110 MB</div>
        </div>
      </div>
    </AbsoluteFill>
  );
};
