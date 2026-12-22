//
//  SearchModal.tsx
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { AnimatePresence, motion } from 'motion/react';
import { ArrowRight, BookOpen, Search, X } from 'lucide-react';
import { useEffect, useMemo, useRef, useState } from 'react';
import { localePath, type Locale } from '../i18n/config';
import { DOC_SECTIONS } from '../i18n/navigation';
import { SITE_STRINGS } from '../i18n/translations';

interface SearchResult {
  url: string;
  title: string;
  excerpt: string;
  section?: string;
}

interface SearchModalProps {
  locale: Locale;
}

export default function SearchModal({ locale }: SearchModalProps) {
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState('');
  const [results, setResults] = useState<SearchResult[]>([]);
  const [activeIndex, setActiveIndex] = useState(0);
  const [loading, setLoading] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);
  const pagefindRef = useRef<any>(null);

  const strings = SITE_STRINGS[locale];

  const quickItems = useMemo(() => {
    return DOC_SECTIONS.flatMap((section) =>
      section.items.map((item) => ({
        url: localePath(locale, `/docs/${item.slug}`),
        title: item.titles[locale],
        section: section.titles[locale],
        excerpt: section.titles[locale],
      })),
    );
  }, [locale]);

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        setOpen((prev) => !prev);
      } else if (e.key === 'Escape' && open) {
        setOpen(false);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open]);

  useEffect(() => {
    if (open) {
      setTimeout(() => inputRef.current?.focus(), 40);
    } else {
      setQuery('');
      setActiveIndex(0);
    }
  }, [open]);

  useEffect(() => {
    if (!open) return;
    const trimmed = query.trim();
    if (!trimmed) {
      setResults(quickItems.slice(0, 8));
      setActiveIndex(0);
      return;
    }

    let cancelled = false;
    const runSearch = async () => {
      setLoading(true);
      try {
        if (!pagefindRef.current) {
          const pfPath = '/pagefind/pagefind.js';
          const pf = await import(/* @vite-ignore */ pfPath);
          await pf.init();
          pagefindRef.current = pf;
        }
        const search = await pagefindRef.current.search(trimmed);
        const sliced = await Promise.all(
          search.results.slice(0, 12).map((r: any) => r.data()),
        );
        if (cancelled) return;

        const localePrefix = locale === 'zh-cn' ? '/docs/' : `/${locale}/docs/`;
        const mapped: SearchResult[] = sliced
          .filter((item: any) => {
            if (locale === 'zh-cn') {
              return !item.url.startsWith('/zh-tw/') && !item.url.startsWith('/en/');
            }
            return item.url.startsWith(`/${locale}/`);
          })
          .slice(0, 8)
          .map((item: any) => ({
            url: item.url,
            title: item.meta?.title || item.url.replace(localePrefix, ''),
            excerpt: item.excerpt?.replace(/<[^>]+>/g, '') || '',
          }));

        if (mapped.length > 0) {
          setResults(mapped);
          setActiveIndex(0);
          setLoading(false);
          return;
        }
      } catch {
      }

      if (cancelled) return;
      const lower = trimmed.toLowerCase();
      const fallback = quickItems.filter(
        (item) =>
          item.title.toLowerCase().includes(lower) ||
          item.section.toLowerCase().includes(lower) ||
          item.url.toLowerCase().includes(lower),
      );
      setResults(fallback);
      setActiveIndex(0);
      setLoading(false);
    };

    const timer = setTimeout(runSearch, 110);
    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
  }, [query, open, locale, quickItems]);

  const handleKeyDown = (e: React.KeyboardEvent) => {
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      setActiveIndex((prev) => (results.length ? (prev + 1) % results.length : 0));
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      setActiveIndex((prev) =>
        results.length ? (prev - 1 + results.length) % results.length : 0,
      );
    } else if (e.key === 'Enter' && results[activeIndex]) {
      e.preventDefault();
      setOpen(false);
      window.location.href = results[activeIndex].url;
    }
  };

  return (
    <>
      <button
        type="button"
        onClick={() => setOpen(true)}
        className="flex items-center gap-2.5 h-9 px-3 rounded-xl border border-[var(--border-subtle)] bg-[var(--bg-surface)] hover:border-[var(--border-strong)] text-sm text-[var(--text-secondary)] hover:text-[var(--text-primary)] transition cursor-pointer"
        aria-label={strings.docs.searchTitle}
      >
        <Search className="w-3.5 h-3.5 opacity-75" />
        <span className="hidden sm:inline text-xs">{strings.nav.searchPlaceholder}</span>
        <kbd className="hidden md:inline-flex items-center px-1.5 py-0.5 text-[10px] font-mono rounded-md border border-[var(--border-subtle)] bg-[var(--bg-elevated)] text-[var(--text-muted)]">
          {strings.nav.searchShortcut}
        </kbd>
      </button>

      <AnimatePresence>
        {open && (
          <motion.div
            initial={{ opacity: 0 }}
            animate={{ opacity: 1 }}
            exit={{ opacity: 0 }}
            transition={{ duration: 0.16 }}
            onClick={() => setOpen(false)}
            className="fixed inset-0 z-[100] flex items-start justify-center pt-[12vh] px-4 bg-black/60 backdrop-blur-md"
          >
            <motion.div
              initial={{ opacity: 0, scale: 0.96, y: -10 }}
              animate={{ opacity: 1, scale: 1, y: 0 }}
              exit={{ opacity: 0, scale: 0.97, y: -8 }}
              transition={{ type: 'spring', stiffness: 420, damping: 32 }}
              onClick={(e) => e.stopPropagation()}
              className="w-full max-w-xl rounded-2xl border border-[var(--border-strong)] bg-[var(--bg-surface-strong)] shadow-2xl overflow-hidden"
            >
              <div className="flex items-center gap-3 px-4 py-3.5 border-b border-[var(--border-subtle)]">
                <Search className="w-4 h-4 text-[var(--accent)] shrink-0" />
                <input
                  ref={inputRef}
                  type="text"
                  value={query}
                  onChange={(e) => setQuery(e.target.value)}
                  onKeyDown={handleKeyDown}
                  placeholder={strings.docs.searchEmpty}
                  className="w-full bg-transparent text-sm text-[var(--text-primary)] placeholder:text-[var(--text-muted)] focus:outline-none"
                />
                <button
                  type="button"
                  onClick={() => setOpen(false)}
                  className="p-1 rounded-lg text-[var(--text-muted)] hover:text-[var(--text-primary)] hover:bg-[var(--bg-elevated)] transition cursor-pointer"
                  aria-label={strings.docs.close}
                >
                  <X className="w-4 h-4" />
                </button>
              </div>

              <div className="max-h-[54vh] overflow-y-auto p-2">
                {loading && (
                  <div className="px-4 py-6 text-center text-xs text-[var(--text-muted)]">
                    ...
                  </div>
                )}

                {!loading && results.length === 0 && (
                  <div className="px-4 py-10 text-center text-sm text-[var(--text-muted)]">
                    {strings.docs.searchNoResults}
                  </div>
                )}

                {!loading &&
                  results.map((item, idx) => {
                    const active = idx === activeIndex;
                    return (
                      <a
                        key={`${item.url}-${idx}`}
                        href={item.url}
                        onClick={() => setOpen(false)}
                        onMouseEnter={() => setActiveIndex(idx)}
                        className={`flex items-start gap-3 px-3.5 py-2.5 rounded-xl transition ${
                          active
                            ? 'bg-[var(--accent-soft)] text-[var(--text-primary)]'
                            : 'text-[var(--text-secondary)] hover:bg-[var(--bg-elevated)]'
                        }`}
                      >
                        <BookOpen className="w-4 h-4 mt-0.5 shrink-0 text-[var(--accent)]" />
                        <div className="min-w-0 flex-1">
                          <div className="text-sm font-medium text-[var(--text-primary)] truncate">
                            {item.title}
                          </div>
                          {item.excerpt && (
                            <div className="text-xs text-[var(--text-muted)] line-clamp-2 mt-0.5">
                              {item.excerpt}
                            </div>
                          )}
                        </div>
                        <ArrowRight
                          className={`w-3.5 h-3.5 mt-1 shrink-0 transition ${
                            active ? 'opacity-100 translate-x-0 text-[var(--accent)]' : 'opacity-0 -translate-x-1'
                          }`}
                        />
                      </a>
                    );
                  })}
              </div>

              <div className="px-4 py-2.5 border-t border-[var(--border-subtle)] bg-[var(--bg-elevated)]/60 flex items-center justify-between text-[11px] text-[var(--text-muted)]">
                <span>{strings.docs.searchHint}</span>
                <span className="font-mono">Pagefind</span>
              </div>
            </motion.div>
          </motion.div>
        )}
      </AnimatePresence>
    </>
  );
}
