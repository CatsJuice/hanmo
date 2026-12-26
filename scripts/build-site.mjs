// Build the website (home, /privacy, /support) in every language.
//   node scripts/build-site.mjs [outDir]    default: apps/site/dist
// Static assets come from apps/site/public, page templates from
// apps/site/pages.mjs and the copy from apps/site/locales/. The first locale
// is served at /, the others under /<path>/.
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { PAGES } from '../apps/site/pages.mjs';
import { LOCALES } from '../apps/site/locales/index.mjs';

const root = fileURLToPath(new URL('..', import.meta.url));
const site = resolve(root, 'apps/site');

export function buildSite(out = resolve(site, 'dist'), { clean = true } = {}) {
  if (clean) rmSync(out, { recursive: true, force: true });
  cpSync(resolve(site, 'public'), out, { recursive: true });

  const detect = LOCALES.map(({ code, path, match }) => ({ code, path, match }));
  const src = readFileSync(resolve(site, 'lang.js'), 'utf8');
  if (src.split('__LOCALES__').length !== 2) throw new Error('lang.js must contain __LOCALES__ exactly once');
  const langJs = src.replace('__LOCALES__', JSON.stringify(detect));
  writeFileSync(resolve(out, 'lang.js'), langJs);

  for (const locale of LOCALES) {
    for (const page of PAGES) {
      const rel = locale.path + page.path;
      const depth = rel.split('/').length - 1;
      const base = '../'.repeat(depth);
      const href = (id, l = locale) => {
        const target = l.path + PAGES.find((p) => p.id === id).path;
        return base + target || './';
      };
      const html = page.render({ t: locale.t, locale, locales: LOCALES, page, base, href });
      const file = resolve(out, rel, 'index.html');
      mkdirSync(dirname(file), { recursive: true });
      writeFileSync(file, html);
    }
  }
  console.log(`Site built in ${out} (${LOCALES.length} languages × ${PAGES.length} pages)`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  buildSite(process.argv[2] ? resolve(process.argv[2]) : undefined);
}
