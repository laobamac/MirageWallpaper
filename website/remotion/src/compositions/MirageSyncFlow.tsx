//
//  MirageSyncFlow.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { AbsoluteFill, Img, OffthreadVideo, staticFile, useCurrentFrame } from 'remotion';

export const MirageSyncFlow = () => {
  const frame = useCurrentFrame();
  const t = (frame % 300) / 300;
  const pct = Math.min(100, Math.round(((frame % 240) / 240) * 100));

  return (
    <AbsoluteFill
      style={{
        background: 'radial-gradient(circle at 50% 45%, #111c36 0%, #05070d 72%)',
        fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang SC", sans-serif',
        color: '#f8fafc',
        padding: 48,
        justifyContent: 'space-between',
      }}
    >
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <div>
          <div style={{ fontSize: 12.5, fontFamily: 'ui-monospace, Menlo, monospace', color: '#22d3ee', letterSpacing: 1.5 }}>
            MIRAGE SYNC V2 · MRGSYNC1 PROTOCOL
          </div>
          <div style={{ fontSize: 30, fontWeight: 750, marginTop: 4 }}>
            End-to-End Encrypted LAN Wallpaper Transfer
          </div>
        </div>
        <div
          style={{
            padding: '8px 14px',
            borderRadius: 12,
            background: 'rgba(16,185,129,0.14)',
            border: '1px solid rgba(16,185,129,0.35)',
            fontFamily: 'ui-monospace, Menlo, monospace',
            fontSize: 12,
            color: '#6ee7b7',
          }}
        >
          SPAKE2-P256 · AES-GCM
        </div>
      </div>

      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 28 }}>
        <div
          style={{
            width: 340,
            padding: 20,
            borderRadius: 20,
            background: 'rgba(12,17,32,0.88)',
            border: '1.5px solid rgba(99,102,241,0.45)',
          }}
        >
          <div style={{ display: 'flex', alignItems: 'center', gap: 10, marginBottom: 14 }}>
            <Img src={staticFile('app-icon.png')} style={{ width: 28, height: 28, borderRadius: 7 }} />
            <div>
              <div style={{ fontSize: 15, fontWeight: 700 }}>Mirage for macOS</div>
              <div style={{ fontSize: 11, color: '#94a3b8', fontFamily: 'ui-monospace, Menlo, monospace' }}>_mirage-sync._tcp :7895</div>
            </div>
          </div>
          <div style={{ height: 185, borderRadius: 12, overflow: 'hidden', position: 'relative' }}>
            <OffthreadVideo
              src={staticFile('media/wallpapers/mafei-mingyue.mp4')}
              muted
              style={{ width: '100%', height: '100%', objectFit: 'cover' }}
            />
            <div style={{ position: 'absolute', bottom: 8, left: 8, padding: '4px 8px', borderRadius: 8, background: 'rgba(0,0,0,0.82)', fontSize: 11 }}>
              麻匪 Astra 明月 · Hope麻匪
            </div>
          </div>
        </div>

        <div style={{ flex: 1, display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 16 }}>
          <div
            style={{
              padding: '8px 18px',
              borderRadius: 12,
              background: 'rgba(99,102,241,0.16)',
              border: '1px solid rgba(129,140,248,0.4)',
              fontFamily: 'ui-monospace, Menlo, monospace',
              fontSize: 15,
              letterSpacing: 3,
              color: '#c7d2fe',
            }}
          >
            PIN 482 917
          </div>

          <div style={{ width: '100%', height: 8, borderRadius: 99, background: 'rgba(148,163,184,0.18)', position: 'relative', overflow: 'hidden' }}>
            <div
              style={{
                position: 'absolute',
                left: `${((t * 4) % 1) * 78}%`,
                width: '28%',
                height: '100%',
                borderRadius: 99,
                background: 'linear-gradient(90deg, #6366f1, #22d3ee, #34d399)',
              }}
            />
          </div>

          <div style={{ fontFamily: 'ui-monospace, Menlo, monospace', fontSize: 12, color: '#94a3b8' }}>
            256 KB Encrypted Chunks · {pct}% · Resumable
          </div>
        </div>

        <div
          style={{
            width: 224,
            padding: 16,
            borderRadius: 28,
            background: 'rgba(12,17,32,0.9)',
            border: '2px solid rgba(34,211,238,0.45)',
          }}
        >
          <div style={{ fontSize: 13.5, fontWeight: 700, textAlign: 'center', marginBottom: 10 }}>
            Mirage Mobile
          </div>
          <div style={{ height: 260, borderRadius: 18, overflow: 'hidden', position: 'relative' }}>
            <OffthreadVideo
              src={staticFile('media/wallpapers/mafei-mingyue.mp4')}
              muted
              style={{ width: '100%', height: '100%', objectFit: 'cover', opacity: 0.45 + (pct / 100) * 0.55 }}
            />
            <div style={{ position: 'absolute', inset: 'auto 0 0 0', padding: 10, background: 'rgba(2,6,23,0.88)', fontSize: 11, textAlign: 'center', fontFamily: 'ui-monospace, Menlo, monospace', color: '#67e8f9' }}>
              raw-scene · Lossless
            </div>
          </div>
        </div>
      </div>

      <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 12, color: '#94a3b8', fontFamily: 'ui-monospace, Menlo, monospace' }}>
        <span>Capabilities: raw-scene · raw-web · raw-video · resume</span>
        <span>Also supports WE Android .mpkg via C++20 SceneMobileConverter</span>
      </div>
    </AbsoluteFill>
  );
};
