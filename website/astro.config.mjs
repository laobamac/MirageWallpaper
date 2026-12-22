//
//  astro.config.mjs
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import mdx from '@astrojs/mdx';
import react from '@astrojs/react';
import sitemap from '@astrojs/sitemap';
import tailwindcss from '@tailwindcss/vite';
import { defineConfig } from 'astro/config';

export default defineConfig({
  site: 'https://mirage.simplehac.cn',
  output: 'static',
  trailingSlash: 'ignore',
  integrations: [
    react(),
    mdx(),
    sitemap({
      i18n: {
        defaultLocale: 'zh-cn',
        locales: {
          'zh-cn': 'zh-CN',
          'zh-tw': 'zh-TW',
          en: 'en-US',
        },
      },
    }),
  ],
  vite: {
    plugins: [tailwindcss()],
    build: {
      chunkSizeWarningLimit: 1000,
    },
  },
  markdown: {
    shikiConfig: {
      themes: {
        light: 'github-light',
        dark: 'github-dark-dimmed',
      },
      wrap: false,
    },
  },
  i18n: {
    defaultLocale: 'zh-cn',
    locales: ['zh-cn', 'zh-tw', 'en'],
    routing: {
      prefixDefaultLocale: false,
    },
  },
});
