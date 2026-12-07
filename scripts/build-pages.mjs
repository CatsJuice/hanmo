// Assemble the site in _site/, served from Cloudflare (see wrangler.jsonc):
//   /            the website in every language (see scripts/build-site.mjs)
//   /app/        the web version (apps/web/dist)
// Run `pnpm build` first so apps/web/dist exists.
import { cpSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { buildSite } from './build-site.mjs';

const root = fileURLToPath(new URL('..', import.meta.url));
const out = `${root}_site`;
const app = `${root}apps/web/dist`;

if (!existsSync(`${app}/index.html`)) {
  console.error('apps/web/dist is missing, run `pnpm build` first.');
  process.exit(1);
}

buildSite(out);
cpSync(app, `${out}/app`, { recursive: true });
console.log('Site assembled in _site/');
