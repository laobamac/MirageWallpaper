//
//  HeroMirageShowcase.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { AbsoluteFill, Easing, Img, OffthreadVideo, Sequence, interpolate, staticFile, useCurrentFrame } from 'remotion';

export const HeroMirageShowcase = () => {
  const frame = useCurrentFrame();
  const total = 360;
  const phase = (frame % total) / total;
  const crossfade = interpolate(
    frame,
    [0, 155, 185, 330, 360],
    [0, 0, 1, 1, 0],
    { easing: Easing.inOut(Easing.cubic), extrapolateLeft: 'clamp', extrapolateRight: 'clamp' },
  );

  const bloomSlider = 64 + Math.sin(phase * Math.PI * 2) * 18;
  const audioSlider = 50 + Math.cos(phase * Math.PI * 2) * 16;

  return (
    <AbsoluteFill
      style={{
        background: 'radial-gradient(circle at 50% 0%, #1d1430 0%, #05070d 72%)',
        fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang SC", "Inter", sans-serif',
        justifyContent: 'center',
        alignItems: 'center',
      }}
    >
      <div
        style={{
          width: 1120,
          height: 610,
          borderRadius: 24,
          background: '#080b14',
          border: '1.5px solid rgba(148,163,184,0.24)',
          boxShadow: '0 40px 100px rgba(0,0,0,0.72), inset 0 1px 0 rgba(255,255,255,0.12)',
          overflow: 'hidden',
          position: 'relative',
        }}
      >
        <AbsoluteFill style={{ overflow: 'hidden' }}>
          <AbsoluteFill>
            <OffthreadVideo
              src={staticFile('media/wallpapers/mafei-huangquan.mp4')}
              muted
              style={{ width: '100%', height: '100%', objectFit: 'cover' }}
            />
          </AbsoluteFill>

          <Sequence from={150} durationInFrames={210}>
            <AbsoluteFill style={{ opacity: crossfade }}>
              <OffthreadVideo
                src={staticFile('media/wallpapers/mafei-mingyue.mp4')}
                muted
                style={{ width: '100%', height: '100%', objectFit: 'cover' }}
              />
            </AbsoluteFill>
          </Sequence>

          <div
            style={{
              position: 'absolute',
              inset: 0,
              background:
                'linear-gradient(180deg, rgba(2,6,23,0.34) 0%, transparent 24%, rgba(2,6,23,0.44) 100%)',
              pointerEvents: 'none',
            }}
          />
        </AbsoluteFill>

        <div
          style={{
            position: 'absolute',
            top: 0,
            left: 0,
            right: 0,
            height: 36,
            background: 'rgba(5, 8, 18, 0.92)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            padding: '0 22px',
            borderBottom: '1px solid rgba(255,255,255,0.08)',
          }}
        >
          <div style={{ display: 'flex', alignItems: 'center', gap: 14, color: '#e2e8f0', fontSize: 13, fontWeight: 600 }}>
            <Img src={staticFile('app-icon.png')} style={{ width: 18, height: 18, borderRadius: 4 }} />
            <span>Mirage</span>
            <span style={{ color: '#94a3b8', fontWeight: 400 }}>Scene · Video · Web</span>
          </div>

          <div
            style={{
              position: 'absolute',
              left: '50%',
              top: 0,
              transform: 'translateX(-50%)',
              width: 158,
              height: 28,
              background: '#000000',
              borderBottomLeftRadius: 12,
              borderBottomRightRadius: 12,
              border: '1px solid rgba(255,255,255,0.06)',
              borderTop: 'none',
            }}
          />

          <div style={{ display: 'flex', alignItems: 'center', gap: 12, fontSize: 12, color: '#cbd5e1', fontFamily: 'ui-monospace, Menlo, monospace' }}>
            <span style={{ color: '#34d399' }}>● 60 FPS</span>
            <span>MetalFX</span>
            <span>23:55</span>
          </div>
        </div>

        <div
          style={{
            position: 'absolute',
            right: 28,
            top: 66,
            width: 308,
            borderRadius: 18,
            background: 'rgba(9, 13, 25, 0.88)',
            border: '1px solid rgba(148,163,184,0.22)',
            padding: 20,
            color: '#f8fafc',
            boxShadow: '0 24px 60px rgba(0,0,0,0.48)',
          }}
        >
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: 14 }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
              <Img src={staticFile('app-icon.png')} style={{ width: 28, height: 28, borderRadius: 7 }} />
              <div>
                <div style={{ fontSize: 13.5, fontWeight: 700 }}>Mirage Inspector</div>
                <div style={{ fontSize: 11, color: '#94a3b8', fontFamily: 'ui-monospace, Menlo, monospace' }}>
                  SceneWallpaper · Baked
                </div>
              </div>
            </div>
            <span
              style={{
                padding: '3px 8px',
                borderRadius: 999,
                fontSize: 10.5,
                fontFamily: 'ui-monospace, Menlo, monospace',
                background: 'rgba(99,102,241,0.22)',
                color: '#a5b4fc',
                border: '1px solid rgba(255,255,255,0.12)',
              }}
            >
              MoltenVK
            </span>
          </div>

          <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
            {[
              { label: 'MetalFX Upscaling', val: 86, color: '#6366f1' },
              { label: 'HDR Post-Processing', val: bloomSlider, color: '#22d3ee' },
              { label: 'Audio Spectrum Gain', val: audioSlider, color: '#a855f7' },
            ].map((row) => (
              <div key={row.label}>
                <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 11.5, color: '#cbd5e1', marginBottom: 5 }}>
                  <span>{row.label}</span>
                  <span style={{ fontFamily: 'ui-monospace, Menlo, monospace', color: '#f8fafc' }}>
                    {Math.round(row.val)}%
                  </span>
                </div>
                <div style={{ height: 6, borderRadius: 99, background: 'rgba(148,163,184,0.18)', overflow: 'hidden' }}>
                  <div
                    style={{
                      width: `${row.val}%`,
                      height: '100%',
                      borderRadius: 99,
                      background: row.color,
                    }}
                  />
                </div>
              </div>
            ))}
          </div>

          <div
            style={{
              marginTop: 16,
              paddingTop: 12,
              borderTop: '1px solid rgba(148,163,184,0.14)',
              display: 'flex',
              justifyContent: 'space-between',
              fontSize: 11,
              color: '#94a3b8',
              fontFamily: 'ui-monospace, Menlo, monospace',
            }}
          >
            <span>MSAA ×4</span>
            <span>Notch Mask: ON</span>
            <span>macOS Native</span>
          </div>
        </div>

        <div
          style={{
            position: 'absolute',
            left: 28,
            bottom: 24,
            width: 346,
            height: 40,
            borderRadius: 14,
            background: 'rgba(8, 12, 24, 0.92)',
            border: '1px solid rgba(255,255,255,0.14)',
            color: '#f1f5f9',
            overflow: 'hidden',
          }}
        >
          <div
            style={{
              position: 'absolute',
              inset: 0,
              padding: '0 16px',
              display: 'flex',
              alignItems: 'center',
              gap: 10,
              opacity: 1 - crossfade,
            }}
          >
            <span style={{ width: 8, height: 8, borderRadius: 99, background: '#818cf8', flexShrink: 0 }} />
            <span style={{ fontSize: 13, fontWeight: 600, whiteSpace: 'nowrap' }}>麻匪 NIXEU 黄泉</span>
            <span style={{ fontSize: 12, color: '#94a3b8', whiteSpace: 'nowrap' }}>by Hope麻匪 · NIXEU</span>
          </div>

          <div
            style={{
              position: 'absolute',
              inset: 0,
              padding: '0 16px',
              display: 'flex',
              alignItems: 'center',
              gap: 10,
              opacity: crossfade,
            }}
          >
            <span style={{ width: 8, height: 8, borderRadius: 99, background: '#22d3ee', flexShrink: 0 }} />
            <span style={{ fontSize: 13, fontWeight: 600, whiteSpace: 'nowrap' }}>麻匪 Astra 明月</span>
            <span style={{ fontSize: 12, color: '#94a3b8', whiteSpace: 'nowrap' }}>by Hope麻匪</span>
          </div>
        </div>
      </div>
    </AbsoluteFill>
  );
};
