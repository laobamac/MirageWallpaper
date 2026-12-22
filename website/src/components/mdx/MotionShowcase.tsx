//
//  MotionShowcase.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { Pause, Play, Sparkles } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';

interface MotionShowcaseProps {
  src: string;
  poster: string;
  caption?: string;
  badge?: string;
  creditTitle?: string;
  creditAuthor?: string;
  aspect?: 'video' | 'wide';
}

export default function MotionShowcase({
  src,
  poster,
  caption,
  badge = 'Remotion · 60 FPS',
  creditTitle,
  creditAuthor,
  aspect = 'video',
}: MotionShowcaseProps) {
  const videoRef = useRef<HTMLVideoElement>(null);
  const [playing, setPlaying] = useState(true);

  useEffect(() => {
    const el = videoRef.current;
    if (!el) return;

    const prefersReduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    if (prefersReduced) {
      el.pause();
      setPlaying(false);
      return;
    }

    const observer = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) {
            el.play().then(() => setPlaying(true)).catch(() => {});
          } else {
            el.pause();
          }
        }
      },
      { threshold: 0.25 },
    );

    observer.observe(el);
    return () => observer.disconnect();
  }, []);

  const togglePlay = () => {
    const el = videoRef.current;
    if (!el) return;
    if (el.paused) {
      el.play().then(() => setPlaying(true)).catch(() => {});
    } else {
      el.pause();
      setPlaying(false);
    }
  };

  return (
    <figure className="not-prose my-7">
      <div className="rounded-2xl overflow-hidden border border-[var(--border-strong)] bg-[#060913] shadow-2xl shadow-indigo-950/30">
        <div className="relative">
          <video
            ref={videoRef}
            src={src}
            poster={poster}
            muted
            loop
            playsInline
            preload="metadata"
            className={`w-full block object-cover ${
              aspect === 'wide' ? 'aspect-[16/9]' : 'aspect-video'
            }`}
          />
        </div>

        <div className="px-3.5 py-2.5 border-t border-white/10 bg-[#090e1b] flex items-center justify-between gap-3 text-[11px]">
          <div className="flex items-center gap-2 text-slate-300 font-mono min-w-0">
            <Sparkles className="w-3.5 h-3.5 text-cyan-300 shrink-0" />
            <span className="truncate">{badge}</span>
          </div>

          <div className="flex items-center gap-3 shrink-0">
            {creditTitle && creditAuthor && (
              <div className="hidden sm:flex items-center gap-1.5 text-slate-300">
                <span className="opacity-70">{creditTitle}</span>
                <span className="opacity-35">·</span>
                <span className="font-medium text-cyan-300">{creditAuthor}</span>
              </div>
            )}

            <button
              type="button"
              onClick={togglePlay}
              className="h-7 w-7 rounded-lg bg-white/8 hover:bg-white/15 border border-white/12 flex items-center justify-center text-white transition cursor-pointer"
              aria-label={playing ? 'Pause animation' : 'Play animation'}
            >
              {playing ? <Pause className="w-3 h-3" /> : <Play className="w-3 h-3 ml-0.5" />}
            </button>
          </div>
        </div>
      </div>

      {caption && (
        <figcaption className="mt-2.5 text-center text-xs text-[var(--text-muted)]">
          {caption}
        </figcaption>
      )}
    </figure>
  );
}
