// The 小红书 小工具 build: the same app as one classic script for the container's oldest WebView
// (Chrome 61), with `./host` pointed at the container instead of the browser. The package itself
// (index.html, the samples, the zip) is put together by scripts/build-xhs.mjs; run `pnpm build:xhs`.
import { defineConfig } from 'vite';

export default defineConfig({
  base: './',
  // The package takes only what scripts/build-xhs.mjs puts in it.
  publicDir: false,
  resolve: {
    alias: [{ find: /^(\.\.?\/)+host$/, replacement: decodeURIComponent(new URL('./src/host/xhs.ts', import.meta.url).pathname) }],
  },
  build: {
    target: ['es2017', 'chrome61'],
    cssTarget: 'chrome61',
    sourcemap: false,
    outDir: 'dist-xhs',
    emptyOutDir: true,
    lib: {
      entry: 'src/main.xhs.ts',
      formats: ['iife'],
      name: 'Hanmo',
      fileName: () => 'app.js',
    },
    rollupOptions: { output: { assetFileNames: 'style[extname]' } },
  },
});
