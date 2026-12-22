//
//  render-all.mjs
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync } from 'node:fs';
import path from 'node:path';

const outDir = path.resolve('../public/media/motion');
mkdirSync(outDir, { recursive: true });

const browserCandidates = [
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
  '/Applications/Chromium.app/Contents/MacOS/Chromium',
];
const browserExec = browserCandidates.find((p) => existsSync(p));
const browserArgs = browserExec ? [`--browser-executable=${browserExec}`] : [];

const allJobs = [
  { id: 'HeroMirageShowcase', file: 'hero-showcase', stillFrame: 45 },
  { id: 'RenderEnginesPipeline', file: 'render-engines', stillFrame: 30 },
  { id: 'LockScreenModes', file: 'lock-screen-modes', stillFrame: 40 },
  { id: 'EditorMetalInterop', file: 'editor-metal-interop', stillFrame: 60 },
  { id: 'MirageSyncFlow', file: 'mirage-sync-flow', stillFrame: 90 },
  { id: 'OfflineBakerFlow', file: 'offline-baker-flow', stillFrame: 120 },
];

const filter = new Set(process.argv.slice(2));
const jobs = filter.size ? allJobs.filter((j) => filter.has(j.id)) : allJobs;

for (const job of jobs) {
  const mp4Path = path.join(outDir, `${job.file}.mp4`);
  const jpgPath = path.join(outDir, `${job.file}.jpg`);
  console.log(`Rendering ${job.id} -> ${mp4Path}`);
  execFileSync(
    'npx',
    [
      'remotion',
      'render',
      'src/index.ts',
      job.id,
      mp4Path,
      '--codec=h264',
      '--crf=23',
      '--pixel-format=yuv420p',
      '--concurrency=4',
      '--log=warn',
      ...browserArgs,
    ],
    { stdio: 'inherit' },
  );
  execFileSync(
    'npx',
    [
      'remotion',
      'still',
      'src/index.ts',
      job.id,
      jpgPath,
      `--frame=${job.stillFrame}`,
      '--image-format=jpeg',
      '--jpeg-quality=86',
      '--log=warn',
      ...browserArgs,
    ],
    { stdio: 'inherit' },
  );
}
console.log('Selected Remotion motion assets rendered.');
