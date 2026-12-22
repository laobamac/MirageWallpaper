//
//  config.ts
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

export type Locale = 'zh-cn' | 'zh-tw' | 'en';

export const LOCALES: readonly Locale[] = ['zh-cn', 'zh-tw', 'en'] as const;
export const DEFAULT_LOCALE: Locale = 'zh-cn';

export const LOCALE_META: Record<
  Locale,
  { label: string; shortLabel: string; htmlLang: string; prefix: string }
> = {
  'zh-cn': {
    label: '简体中文',
    shortLabel: '简中',
    htmlLang: 'zh-CN',
    prefix: '',
  },
  'zh-tw': {
    label: '繁體中文',
    shortLabel: '繁中',
    htmlLang: 'zh-TW',
    prefix: '/zh-tw',
  },
  en: {
    label: 'English',
    shortLabel: 'EN',
    htmlLang: 'en',
    prefix: '/en',
  },
};

export function localePath(locale: Locale, path: string): string {
  const clean = path.startsWith('/') ? path : `/${path}`;
  const prefix = LOCALE_META[locale].prefix;
  if (clean === '/') {
    return prefix ? `${prefix}/` : '/';
  }
  return `${prefix}${clean}`;
}

export function switchLocaleUrl(currentPath: string, targetLocale: Locale): string {
  let stripped = currentPath;
  if (stripped.startsWith('/zh-tw/')) {
    stripped = stripped.slice(6);
  } else if (stripped === '/zh-tw') {
    stripped = '/';
  } else if (stripped.startsWith('/en/')) {
    stripped = stripped.slice(3);
  } else if (stripped === '/en') {
    stripped = '/';
  }
  return localePath(targetLocale, stripped || '/');
}

export function getLocaleFromPath(pathname: string): Locale {
  if (pathname === '/zh-tw' || pathname.startsWith('/zh-tw/')) return 'zh-tw';
  if (pathname === '/en' || pathname.startsWith('/en/')) return 'en';
  return 'zh-cn';
}
