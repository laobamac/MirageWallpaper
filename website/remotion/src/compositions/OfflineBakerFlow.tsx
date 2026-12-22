//
//  OfflineBakerFlow.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { AbsoluteFill, OffthreadVideo, staticFile, useCurrentFrame } from 'remotion';

export const OfflineBakerFlow = () => {
  const frame = useCurrentFrame();
  const progress = (frame % 300) / 300;
  const totalFrames = 1800;
  const currentSample = Math.floor(progress * totalFrames);

  return (
    <AbsoluteFill
      style={{
        background: 'linear-gradient(150deg, #05070d 0%, #0d1326 60%, #070a14 100%)',
        fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang SC", sans-serif',
        color: '#f8fafc',
        padding: 46,
        justifyContent: 'space-between',
      }}
    >
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <div>
          <div style={{ fontSize: 12.5, fontFamily: 'ui-monospace, Menlo, monospace', color: '#a855f7', letterSpacing: 1.5 }}>
            OFFLINE BAKING ENGINE · SCENEBAKER · WEBBAKER · VIDEOBAKER
          </div>
          <div style={{ fontSize: 30, fontWeight: 750, marginTop: 4 }}>
            Deterministic 4K 60 FPS Video Baking
          </div>
        </div>
        <div
          style={{
            padding: '8px 14px',
            borderRadius: 12,
            background: 'rgba(168,85,247,0.16)',
            border: '1px solid rgba(168,85,247,0.4)',
            fontFamily: 'ui-monospace, Menlo, monospace',
            fontSize: 12,
            color: '#e9d5ff',
          }}
        >
          3840 × 2160 · 60 FPS · SDR
        </div>
      </div>

      <div style={{ display: 'flex', gap: 28, alignItems: 'center' }}>
        <div
          style={{
            flex: 1,
            height: 360,
            borderRadius: 20,
            overflow: 'hidden',
            border: '1.5px solid rgba(168,85,247,0.42)',
            position: 'relative',
          }}
        >
          <OffthreadVideo
            src={staticFile('media/wallpapers/mafei-huangquan.mp4')}
            muted
            style={{ width: '100%', height: '100%', objectFit: 'cover' }}
          />
          <div
            style={{
              position: 'absolute',
              top: 0,
              bottom: 0,
              left: `${progress * 100}%`,
              width: 3,
              background: '#22d3ee',
              boxShadow: '0 0 24px #22d3ee',
            }}
          />
          <div
            style={{
              position: 'absolute',
              bottom: 14,
              left: 16,
              padding: '6px 12px',
              borderRadius: 10,
              background: 'rgba(2,6,23,0.86)',
              fontSize: 12,
            }}
          >
            麻匪 NIXEU 黄泉 · by Hope麻匪 (Baked via SceneBaker)
          </div>
        </div>

        <div
          style={{
            width: 340,
            display: 'flex',
            flexDirection: 'column',
            gap: 14,
          }}
        >
          {[
            { k: 'Frame Index', v: `${currentSample} / ${totalFrames}` },
            { k: 'Warmup Window', v: '2.0s · Seed #1' },
            { k: 'Target Bitrate', v: '79.6 Mbps (HQ)' },
            { k: 'Output Container', v: 'Hardware H.264 / HEVC' },
          ].map((row) => (
            <div
              key={row.k}
              style={{
                padding: '14px 16px',
                borderRadius: 14,
                background: 'rgba(15,23,42,0.84)',
                border: '1px solid rgba(148,163,184,0.18)',
              }}
            >
              <div style={{ fontSize: 11, color: '#94a3b8', fontFamily: 'ui-monospace, Menlo, monospace' }}>
                {row.k}
              </div>
              <div style={{ fontSize: 16, fontWeight: 700, marginTop: 4, fontFamily: 'ui-monospace, Menlo, monospace' }}>
                {row.v}
              </div>
            </div>
          ))}
        </div>
      </div>

      <div>
        <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 12, fontFamily: 'ui-monospace, Menlo, monospace', color: '#cbd5e1', marginBottom: 8 }}>
          <span>Batch Queue Progress</span>
          <span>{Math.round(progress * 100)}%</span>
        </div>
        <div style={{ height: 10, borderRadius: 99, background: 'rgba(148,163,184,0.18)', overflow: 'hidden' }}>
          <div
            style={{
              width: `${progress * 100}%`,
              height: '100%',
              borderRadius: 99,
              background: 'linear-gradient(90deg, #6366f1, #22d3ee, #a855f7)',
            }}
          />
        </div>
      </div>
    </AbsoluteFill>
  );
};
