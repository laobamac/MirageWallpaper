//
//  RenderEnginesPipeline.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { AbsoluteFill, Img, Loop, OffthreadVideo, staticFile, useCurrentFrame } from 'remotion';

const LANES = [
  {
    name: 'SceneRenderer',
    proc: 'SceneWallpaper',
    stack: 'C++20 · Vulkan · MoltenVK · MetalFX · QuickJS',
    color: '#818cf8',
    video: 'media/wallpapers/mafei-huangquan.mp4',
    loopFrames: 360,
    wp: '麻匪 NIXEU 黄泉 · Hope麻匪',
  },
  {
    name: 'VideoRenderer',
    proc: 'VideoWallpaper',
    stack: 'AVFoundation · VideoToolbox · FFmpeg 8.1.2 · dav1d',
    color: '#22d3ee',
    video: 'media/wallpapers/taibusi-video.mp4',
    loopFrames: 360,
    wp: '太卜司夏日派对 · 夜来枫羽生',
  },
  {
    name: 'WebRenderer',
    proc: 'WebWallpaper',
    stack: 'Native WKWebView · Live2D · vDSP 64-Band FFT',
    color: '#c084fc',
    video: 'media/wallpapers/nikke-dreamlake-web.mp4',
    loopFrames: 240,
    wp: 'NIKKE 莉贝雷利奥：梦境湖 · kfimo',
  },
];

export const RenderEnginesPipeline = () => {
  const frame = useCurrentFrame();
  const t = (frame % 300) / 300;
  const activeIdx = Math.floor(t * 3) % 3;

  return (
    <AbsoluteFill
      style={{
        background: 'linear-gradient(145deg, #05070d 0%, #0b1122 55%, #060914 100%)',
        fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang SC", sans-serif',
        padding: 46,
        color: '#f8fafc',
      }}
    >
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 28 }}>
        <div>
          <div style={{ fontSize: 13, fontFamily: 'ui-monospace, Menlo, monospace', color: '#818cf8', letterSpacing: 1.4 }}>
            ISOLATED MULTI-PROCESS RENDERING
          </div>
          <div style={{ fontSize: 30, fontWeight: 750, marginTop: 4 }}>
            Three Native macOS Render Engines
          </div>
        </div>
        <div
          style={{
            display: 'flex',
            alignItems: 'center',
            gap: 10,
            padding: '10px 16px',
            borderRadius: 14,
            background: 'rgba(15,23,42,0.88)',
            border: '1px solid rgba(148,163,184,0.2)',
          }}
        >
          <Img src={staticFile('app-icon.png')} style={{ width: 26, height: 26, borderRadius: 6 }} />
          <span style={{ fontSize: 13.5, fontWeight: 600 }}>Mirage.app Control Plane</span>
        </div>
      </div>

      <div style={{ display: 'flex', flexDirection: 'column', gap: 20, flex: 1, justifyContent: 'center' }}>
        {LANES.map((lane, idx) => {
          const pulse = (t * 3 + idx * 0.33) % 1;
          const highlighted = idx === activeIdx;
          return (
            <div
              key={lane.name}
              style={{
                display: 'flex',
                alignItems: 'center',
                gap: 22,
                padding: '18px 22px',
                borderRadius: 20,
                background: highlighted ? 'rgba(18, 26, 48, 0.92)' : 'rgba(12, 17, 32, 0.78)',
                border: `1.5px solid ${highlighted ? lane.color : 'rgba(148,163,184,0.16)'}`,
                boxShadow: highlighted ? `0 0 40px ${lane.color}28` : 'none',
              }}
            >
              <div style={{ width: 230 }}>
                <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                  <span style={{ width: 10, height: 10, borderRadius: 99, background: lane.color }} />
                  <span style={{ fontSize: 19, fontWeight: 700 }}>{lane.name}</span>
                </div>
                <div style={{ fontSize: 12, color: '#94a3b8', fontFamily: 'ui-monospace, Menlo, monospace', marginTop: 4 }}>
                  PID Isolated · {lane.proc}
                </div>
              </div>

              <div style={{ flex: 1, position: 'relative', height: 54, display: 'flex', flexDirection: 'column', justifyContent: 'center' }}>
                <div style={{ fontSize: 12.5, color: '#cbd5e1', fontFamily: 'ui-monospace, Menlo, monospace', marginBottom: 10 }}>
                  {lane.stack}
                </div>
                <div style={{ height: 4, borderRadius: 99, background: 'rgba(148,163,184,0.18)', position: 'relative', overflow: 'hidden' }}>
                  <div
                    style={{
                      position: 'absolute',
                      left: `${pulse * 85}%`,
                      width: '24%',
                      height: '100%',
                      borderRadius: 99,
                      background: `linear-gradient(90deg, transparent, ${lane.color}, #ffffff)`,
                    }}
                  />
                </div>
              </div>

              <div
                style={{
                  width: 248,
                  height: 118,
                  borderRadius: 14,
                  overflow: 'hidden',
                  border: `1px solid ${lane.color}66`,
                  position: 'relative',
                }}
              >
                <Loop durationInFrames={lane.loopFrames}>
                  <OffthreadVideo
                    src={staticFile(lane.video)}
                    muted
                    style={{ width: '100%', height: '100%', objectFit: 'cover' }}
                  />
                </Loop>
                <div
                  style={{
                    position: 'absolute',
                    inset: 'auto 0 0 0',
                    padding: '6px 10px',
                    background: 'linear-gradient(transparent, rgba(2,6,23,0.92))',
                    fontSize: 11,
                    color: '#e2e8f0',
                  }}
                >
                  {lane.wp}
                </div>
              </div>
            </div>
          );
        })}
      </div>
    </AbsoluteFill>
  );
};
