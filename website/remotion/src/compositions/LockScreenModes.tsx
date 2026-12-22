//
//  LockScreenModes.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { AbsoluteFill, Easing, OffthreadVideo, interpolate, staticFile, useCurrentFrame } from 'remotion';

export const LockScreenModes = () => {
  const frame = useCurrentFrame();
  const swap = interpolate(frame, [0, 125, 155, 275, 300], [0, 0, 1, 1, 0], {
    easing: Easing.inOut(Easing.cubic),
  });
  const isB = swap > 0.5;

  return (
    <AbsoluteFill
      style={{
        background: 'radial-gradient(circle at 30% 20%, #171d38 0%, #05070d 75%)',
        fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang SC", sans-serif',
        color: '#f8fafc',
        padding: 46,
        display: 'flex',
        flexDirection: 'row',
        alignItems: 'center',
        gap: 40,
      }}
    >
      <div style={{ width: 460 }}>
        <div style={{ fontSize: 12.5, fontFamily: 'ui-monospace, Menlo, monospace', color: isB ? '#22d3ee' : '#818cf8', letterSpacing: 1.5 }}>
          DYNAMIC LOCK SCREEN · FOLLOW DESKTOP
        </div>
        <div style={{ fontSize: 34, fontWeight: 760, lineHeight: 1.18, marginTop: 10 }}>
          {isB ? 'Scheme B · Slot Takeover' : 'Scheme A · Native Extension'}
        </div>
        <div style={{ fontSize: 15, color: '#94a3b8', lineHeight: 1.65, marginTop: 14 }}>
          {isB
            ? 'MirageDynamicLockScreen.saver temporarily takes over the system wallpaper slot on lock and restores cleanly upon unlock.'
            : 'MirageWallpaperExtension.appex renders Scene, Web, and Video wallpapers directly inside macOS 26+ Lock Screen.'}
        </div>

        <div style={{ display: 'flex', flexDirection: 'column', gap: 12, marginTop: 28 }}>
          {[
            { id: 'A', label: 'Scheme A · MirageWallpaperExtension.appex', badge: 'macOS 26+', active: !isB, color: '#6366f1' },
            { id: 'B', label: 'Scheme B · MirageDynamicLockScreen.saver', badge: 'macOS 14.2+', active: isB, color: '#22d3ee' },
          ].map((item) => (
            <div
              key={item.id}
              style={{
                padding: '14px 16px',
                borderRadius: 14,
                background: item.active ? `${item.color}22` : 'rgba(15,23,42,0.65)',
                border: `1.5px solid ${item.active ? item.color : 'rgba(148,163,184,0.16)'}`,
                display: 'flex',
                justifyContent: 'space-between',
                alignItems: 'center',
              }}
            >
              <span style={{ fontSize: 13.5, fontWeight: 600 }}>{item.label}</span>
              <span style={{ fontSize: 11, fontFamily: 'ui-monospace, Menlo, monospace', color: item.color }}>
                {item.badge}
              </span>
            </div>
          ))}
        </div>
      </div>

      <div
        style={{
          flex: 1,
          height: 540,
          borderRadius: 24,
          overflow: 'hidden',
          border: `2px solid ${isB ? 'rgba(34,211,238,0.45)' : 'rgba(129,140,248,0.45)'}`,
          position: 'relative',
          boxShadow: '0 30px 90px rgba(0,0,0,0.65)',
        }}
      >
        <OffthreadVideo
          src={staticFile('media/wallpapers/frieren-night.mp4')}
          muted
          style={{ width: '100%', height: '100%', objectFit: 'cover' }}
        />
        <div
          style={{
            position: 'absolute',
            inset: 0,
            background: 'linear-gradient(180deg, rgba(2,6,23,0.44) 0%, transparent 45%, rgba(2,6,23,0.68) 100%)',
          }}
        />
        <div style={{ position: 'absolute', top: 64, left: 0, right: 0, textAlign: 'center' }}>
          <div style={{ fontSize: 17, fontWeight: 500, color: 'rgba(255,255,255,0.88)' }}>
            Tuesday, December 22
          </div>
          <div style={{ fontSize: 96, fontWeight: 700, letterSpacing: -3, lineHeight: 1.02, color: '#ffffff', textShadow: '0 8px 30px rgba(0,0,0,0.45)' }}>
            23:55
          </div>
        </div>

        <div
          style={{
            position: 'absolute',
            bottom: 26,
            left: 24,
            right: 24,
            display: 'flex',
            justifyContent: 'space-between',
            alignItems: 'center',
            padding: '10px 14px',
            borderRadius: 14,
            background: 'rgba(6, 10, 22, 0.86)',
            border: '1px solid rgba(255,255,255,0.14)',
            fontSize: 12,
          }}
        >
          <span>芙莉莲 轻涟与水之语 · by 夜莺Night</span>
          <span style={{ fontFamily: 'ui-monospace, Menlo, monospace', color: '#34d399' }}>
            ● Follow Desktop Sync
          </span>
        </div>
      </div>
    </AbsoluteFill>
  );
};
