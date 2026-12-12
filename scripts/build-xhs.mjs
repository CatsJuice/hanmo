// Puts the 小红书 小工具 package together: apps/web/dist-xhs/ and build/xhs/hanmo-xhs.zip.
//   index.html            apps/web/index.xhs.html
//   app.js, style.css     the app (apps/web/vite.xhs.config.ts)
//   decor/*.png           the printed decoration, as the web version has it
//   samples/manifest.js   which sample works there are, and their metadata
//   samples/<slug>.js     one sample's recording and thumbnail, loaded when it is asked for
// The container lets the page read a file only as a script, a style sheet, a picture or a font,
// and takes no .bin, so the samples' files go in scripts as base64, in pieces.
// Run through `pnpm build:xhs`.
import { execFileSync } from 'node:child_process';
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const web = join(root, 'apps/web');
const out = join(web, 'dist-xhs');
const zip = join(root, 'build/xhs/hanmo-xhs.zip');
/** How much of a file goes in one base64 string, before encoding. */
const PIECE = 256 * 1024;
const ALLOWED = new Set(['.html', '.css', '.js', '.png', '.jpg', '.jpeg', '.gif', '.webp', '.svg', '.woff', '.woff2', '.json', '.mp3', '.m4a', '.aac', '.wav', '.mp4']);

execFileSync('pnpm', ['exec', 'vite', 'build', '--config', 'vite.xhs.config.ts'], { cwd: web, stdio: 'inherit' });

cpSync(join(web, 'index.xhs.html'), join(out, 'index.html'));
cpSync(join(web, 'public/decor'), join(out, 'decor'), { recursive: true });

const pieces = (file) => {
  const bytes = readFileSync(file);
  const list = [];
  for (let at = 0; at < bytes.length; at += PIECE) list.push(bytes.subarray(at, at + PIECE).toString('base64'));
  return list;
};

const samples = join(web, 'public/samples');
const index = JSON.parse(readFileSync(join(samples, 'index.json'), 'utf8'));
const ids = JSON.parse(readFileSync(join(samples, 'ids.json'), 'utf8'));
const metas = {};
mkdirSync(join(out, 'samples'), { recursive: true });
for (const slug of index) {
  metas[slug] = JSON.parse(readFileSync(join(samples, slug, 'meta.json'), 'utf8'));
  const files = { strokes: pieces(join(samples, slug, 'strokes.bin')), thumb: pieces(join(samples, slug, 'thumb.jpg')) };
  writeFileSync(join(out, 'samples', `${slug}.js`), `window.HanmoSamples.files[${JSON.stringify(slug)}]=${JSON.stringify(files)};\n`);
}
writeFileSync(join(out, 'samples/manifest.js'), `window.HanmoSamples=${JSON.stringify({ index, ids, metas, files: {} })};\n`);

// Only what the container takes, and nothing left over from the build.
const walk = (dir) => readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(dir, e.name)) : [join(dir, e.name)]));
for (const file of walk(out)) {
  if (!ALLOWED.has(extname(file).toLowerCase())) {
    console.warn(`Left out of the package: ${file.slice(out.length + 1)}`);
    rmSync(file);
  }
}
for (const need of ['index.html', 'app.js', 'style.css', 'samples/manifest.js']) {
  if (!existsSync(join(out, need))) throw new Error(`${need} is missing from the package`);
}

// The folder's contents, not the folder: index.html sits at the root of the zip.
mkdirSync(join(root, 'build/xhs'), { recursive: true });
rmSync(zip, { force: true });
execFileSync('zip', ['-q', '-r', '-X', zip, '.', '-x', '*.DS_Store'], { cwd: out, stdio: 'inherit' });
const mib = (n) => `${(n / 1024 / 1024).toFixed(2)} MiB`;
console.log(`Package in apps/web/dist-xhs/ (${walk(out).length} files), zip ${mib(statSync(zip).size)} at build/xhs/hanmo-xhs.zip`);
