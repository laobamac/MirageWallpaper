//
//  Root.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { Composition } from 'remotion';
import { EditorMetalInterop } from './compositions/EditorMetalInterop';
import { HeroMirageShowcase } from './compositions/HeroMirageShowcase';
import { LockScreenModes } from './compositions/LockScreenModes';
import { MirageSyncFlow } from './compositions/MirageSyncFlow';
import { OfflineBakerFlow } from './compositions/OfflineBakerFlow';
import { RenderEnginesPipeline } from './compositions/RenderEnginesPipeline';

export const RemotionRoot = () => {
  return (
    <>
      <Composition
        id="HeroMirageShowcase"
        component={HeroMirageShowcase}
        durationInFrames={360}
        fps={60}
        width={1280}
        height={720}
      />
      <Composition
        id="RenderEnginesPipeline"
        component={RenderEnginesPipeline}
        durationInFrames={300}
        fps={60}
        width={1280}
        height={720}
      />
      <Composition
        id="LockScreenModes"
        component={LockScreenModes}
        durationInFrames={300}
        fps={60}
        width={1280}
        height={720}
      />
      <Composition
        id="EditorMetalInterop"
        component={EditorMetalInterop}
        durationInFrames={300}
        fps={60}
        width={1280}
        height={720}
      />
      <Composition
        id="MirageSyncFlow"
        component={MirageSyncFlow}
        durationInFrames={300}
        fps={60}
        width={1280}
        height={720}
      />
      <Composition
        id="OfflineBakerFlow"
        component={OfflineBakerFlow}
        durationInFrames={300}
        fps={60}
        width={1280}
        height={720}
      />
    </>
  );
};
