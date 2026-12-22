//
//  docs.ts
//  Mirage Website
//
//  Created on 2026/12/22.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import { getCollection, type CollectionEntry } from 'astro:content';
import type { Locale } from '../i18n/config';

export async function getLocaleDocs(locale: Locale): Promise<
  Array<{ slug: string; entry: CollectionEntry<'docs'> }>
> {
  const allDocs = await getCollection('docs');
  const prefix = `${locale}/`;
  return allDocs
    .filter((doc) => doc.id.startsWith(prefix))
    .map((doc) => ({
      slug: doc.id.slice(prefix.length).replace(/\.(md|mdx)$/, ''),
      entry: doc,
    }));
}
