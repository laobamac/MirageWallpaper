//
//  PowerRulesSimulator.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { motion } from 'motion/react';
import { useState } from 'react';
import type { Locale } from '../../i18n/config';

type RuleTrigger = 'none' | 'audio' | 'fullscreen' | 'battery';

export default function PowerRulesSimulator({ locale }: { locale: Locale }) {
  const [coverage, setCoverage] = useState(48);
  const [threshold, setThreshold] = useState(85);
  const [trigger, setTrigger] = useState<RuleTrigger>('none');

  const isPausedByCoverage = coverage >= threshold;
  const effectiveState =
    trigger === 'fullscreen' || trigger === 'battery'
      ? 'stopped'
      : trigger === 'audio'
        ? 'muted'
        : isPausedByCoverage
          ? 'paused'
          : 'running';

  const copy = {
    'zh-cn': {
      badge: 'Interactive · Smart Power Engine',
      windowCov: '当前窗口遮挡率',
      threshLabel: '自动暂停阈值 (1%–100%)',
      triggers: {
        none: '常规桌面',
        audio: '其他应用播音',
        fullscreen: '全屏应用',
        battery: '电池节能策略',
      },
      states: {
        running: { label: '全速渲染中 (60 FPS)', color: '#10b981', gpu: '18%', ram: '140 MB' },
        muted: { label: '渲染继续 · 已自动静音', color: '#f59e0b', gpu: '16%', ram: '140 MB' },
        paused: { label: '遮挡超阈值 · 渲染已暂停 (0 FPS)', color: '#38bdf8', gpu: '0.2%', ram: '115 MB' },
        stopped: { label: '渲染进程已终止 · 内存彻底释放', color: '#a855f7', gpu: '0.0%', ram: '0 MB' },
      },
    },
    'zh-tw': {
      badge: 'Interactive · Smart Power Engine',
      windowCov: '目前視窗遮擋率',
      threshLabel: '自動暫停閾值 (1%–100%)',
      triggers: {
        none: '一般桌面',
        audio: '其他 App 播音',
        fullscreen: '全螢幕 App',
        battery: '電池節能策略',
      },
      states: {
        running: { label: '全速渲染中 (60 FPS)', color: '#10b981', gpu: '18%', ram: '140 MB' },
        muted: { label: '繼續渲染 · 已自動靜音', color: '#f59e0b', gpu: '16%', ram: '140 MB' },
        paused: { label: '遮擋超閾值 · 渲染已暫停 (0 FPS)', color: '#38bdf8', gpu: '0.2%', ram: '115 MB' },
        stopped: { label: '渲染行程已終止 · 記憶體徹底釋放', color: '#a855f7', gpu: '0.0%', ram: '0 MB' },
      },
    },
    en: {
      badge: 'Interactive · Smart Power Engine',
      windowCov: 'Window Coverage',
      threshLabel: 'Pause Threshold (1%–100%)',
      triggers: {
        none: 'Normal Desktop',
        audio: 'Other App Audio',
        fullscreen: 'Fullscreen App',
        battery: 'On Battery Stop',
      },
      states: {
        running: { label: 'Rendering Active (60 FPS)', color: '#10b981', gpu: '18%', ram: '140 MB' },
        muted: { label: 'Rendering · Audio Muted', color: '#f59e0b', gpu: '16%', ram: '140 MB' },
        paused: { label: 'Threshold Exceeded · Paused (0 FPS)', color: '#38bdf8', gpu: '0.2%', ram: '115 MB' },
        stopped: { label: 'Process Stopped · Memory Released', color: '#a855f7', gpu: '0.0%', ram: '0 MB' },
      },
    },
  }[locale];

  const st = copy.states[effectiveState];
  const winWidth = Math.max(40, (coverage / 100) * 380);
  const winHeight = Math.max(30, Math.sqrt(coverage / 100) * 195);

  return (
    <div className="not-prose my-7 rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface)] p-5">
      <div className="flex flex-wrap items-center justify-between gap-2 mb-4">
        <span className="text-xs font-mono uppercase tracking-wider text-[var(--accent)]">
          {copy.badge}
        </span>
        <div className="flex flex-wrap gap-1.5">
          {(['none', 'audio', 'fullscreen', 'battery'] as const).map((t) => (
            <button
              key={t}
              type="button"
              onClick={() => setTrigger(t)}
              className={`px-2.5 py-1 rounded-lg text-xs font-medium border transition cursor-pointer ${
                trigger === t
                  ? 'bg-[var(--accent-soft)] border-[var(--accent)] text-[var(--text-primary)]'
                  : 'border-[var(--border-subtle)] text-[var(--text-secondary)] hover:text-[var(--text-primary)]'
              }`}
            >
              {copy.triggers[t]}
            </button>
          ))}
        </div>
      </div>

      <div className="grid grid-cols-1 md:grid-cols-12 gap-5 items-center">
        <div className="md:col-span-7">
          <svg viewBox="0 0 420 245" className="w-full h-auto rounded-xl border border-[var(--border-subtle)] bg-[#060914]">
            <defs>
              <linearGradient id="wp-bg" x1="0%" y1="0%" x2="100%" y2="100%">
                <stop offset="0%" stopColor="#312e81" />
                <stop offset="50%" stopColor="#0e7490" />
                <stop offset="100%" stopColor="#581c87" />
              </linearGradient>
            </defs>
            <rect
              x="12"
              y="12"
              width="396"
              height="221"
              rx="10"
              fill={effectiveState === 'stopped' ? '#0f172a' : 'url(#wp-bg)'}
              opacity={effectiveState === 'paused' ? 0.45 : 0.92}
            />
            <rect x="12" y="12" width="396" height="18" rx="4" fill="rgba(0,0,0,0.52)" />
            <rect x="184" y="12" width="52" height="12" rx="4" fill="#020617" />

            {effectiveState === 'running' && (
              <motion.circle
                cx="210"
                cy="125"
                r="42"
                fill="none"
                stroke="#67e8f9"
                strokeWidth="2"
                animate={{ r: [32, 62, 32], opacity: [0.85, 0.18, 0.85] }}
                transition={{ duration: 2.6, repeat: Infinity, ease: 'easeInOut' }}
              />
            )}

            <motion.rect
              x={trigger === 'fullscreen' ? 12 : 20 + (380 - winWidth) / 2}
              y={trigger === 'fullscreen' ? 12 : 34 + (195 - winHeight) / 2}
              width={trigger === 'fullscreen' ? 396 : winWidth}
              height={trigger === 'fullscreen' ? 221 : winHeight}
              rx="8"
              fill="rgba(15, 23, 42, 0.88)"
              stroke="rgba(148, 163, 184, 0.45)"
              strokeWidth="1.5"
              transition={{ type: 'spring', stiffness: 260, damping: 28 }}
            />
            <text
              x="210"
              y="128"
              textAnchor="middle"
              fill="#e2e8f0"
              fontSize="12"
              fontFamily="var(--font-mono)"
            >
              {trigger === 'fullscreen' ? '100% Fullscreen App' : `${coverage}% Window Area`}
            </text>
          </svg>
        </div>

        <div className="md:col-span-5 space-y-4">
          <div className="p-3.5 rounded-xl border border-[var(--border-subtle)] bg-[var(--bg-elevated)]/75">
            <div className="flex items-center gap-2 text-xs font-semibold" style={{ color: st.color }}>
              <span className="w-2 h-2 rounded-full" style={{ backgroundColor: st.color }} />
              <span>{st.label}</span>
            </div>
            <div className="grid grid-cols-2 gap-3 mt-3 pt-3 border-t border-[var(--border-subtle)] text-xs">
              <div>
                <div className="text-[var(--text-muted)]">Renderer GPU</div>
                <div className="font-mono text-sm font-semibold text-[var(--text-primary)]">{st.gpu}</div>
              </div>
              <div>
                <div className="text-[var(--text-muted)]">Renderer RAM</div>
                <div className="font-mono text-sm font-semibold text-[var(--text-primary)]">{st.ram}</div>
              </div>
            </div>
          </div>

          <div className="space-y-3">
            <label className="block">
              <div className="flex justify-between text-xs mb-1">
                <span className="text-[var(--text-secondary)]">{copy.windowCov}</span>
                <span className="font-mono font-semibold text-[var(--text-primary)]">{coverage}%</span>
              </div>
              <input
                type="range"
                min={5}
                max={100}
                value={coverage}
                onChange={(e) => {
                  setTrigger('none');
                  setCoverage(Number(e.target.value));
                }}
                className="w-full accent-indigo-500 cursor-pointer"
              />
            </label>

            <label className="block">
              <div className="flex justify-between text-xs mb-1">
                <span className="text-[var(--text-secondary)]">{copy.threshLabel}</span>
                <span className="font-mono font-semibold text-cyan-400">{threshold}%</span>
              </div>
              <input
                type="range"
                min={1}
                max={100}
                value={threshold}
                onChange={(e) => setThreshold(Number(e.target.value))}
                className="w-full accent-cyan-400 cursor-pointer"
              />
            </label>
          </div>
        </div>
      </div>
    </div>
  );
}
