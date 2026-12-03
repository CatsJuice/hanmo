// Builds the App Store screenshots from the raw captures (see capture.sh).
//   node build.mjs <lang,...|all> <set,...|all>
// 1. Each device is one of Apple's product bezels (tools/assets) with the capture in its screen,
//    found as the bezel's clear hole.
// 2. The posters are laid out in HTML and captured at the exact store size, then flattened to
//    RGB with no alpha, as App Store Connect requires.
// Output: marketing/appstore/<lang>/<set>/NN-<slide>.png
import { createRequire } from 'node:module'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync, rmSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { targets, languages } from './slides.mjs'

const here = path.dirname(fileURLToPath(import.meta.url))
const root = path.resolve(here, '..')
const build = path.join(root, 'build')
const assets = path.join(here, 'assets')
const copy = JSON.parse(readFileSync(path.join(here, 'copy.json'), 'utf8'))
const require = createRequire(process.env.PLAYWRIGHT_DIR ?? path.join(process.env.HOME, '.npm/_npx/9833c18b2d85bc59/node_modules/'))
const { chromium } = require('playwright')
const ffmpeg = process.env.FFMPEG ?? '/opt/homebrew/bin/ffmpeg'

const [langArg = 'en', targetArg = 'all'] = process.argv.slice(2)
const langs = langArg === 'all' ? languages : langArg.split(',')
const names = targetArg === 'all' ? Object.keys(targets) : targetArg.split(',')
const raw = (lang, from, scene) => path.join(build, 'raw', lang, from, `${scene}.png`)
const url = file => pathToFileURL(file).href

const browser = await chromium.launch({
  headless: true, args: ['--allow-file-access-from-files'],
  executablePath: process.env.BROWSER ?? '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
})
mkdirSync(path.join(build, 'pages'), { recursive: true })

// A device on its side is its upright bezel turned a quarter counter-clockwise, made here.
const bezelFile = name => name.endsWith('-landscape')
  ? path.join(build, 'bezels', `${name}.png`) : path.join(assets, `${name}.png`)
function turnBezels(names) {
  mkdirSync(path.join(build, 'bezels'), { recursive: true })
  for (const name of names.filter(n => n.endsWith('-landscape'))) {
    const upright = path.join(assets, `${name.replace(/-landscape$/, '')}.png`)
    execFileSync(ffmpeg, ['-v', 'error', '-y', '-i', upright, '-vf', 'transpose=2', '-frames:v', '1', bezelFile(name)])
  }
}

// Each bezel's size and screen: from the middle out, the first pixels that are not clear.
// Top and bottom are read at three and seven tenths of the width, past an island or a camera.
async function measureBezels() {
  const bezels = [...new Set(Object.values(targets).flatMap(t => t.slides.flatMap(s => s.devices.map(d => d.bezel))))]
  turnBezels(bezels)
  const page = await browser.newPage()
  const html = path.join(build, 'pages', 'measure.html')
  writeFileSync(html, '<html><body></body></html>')
  await page.goto(url(html))
  const measured = {}
  for (const bezel of bezels) {
    measured[bezel] = await page.evaluate(async src => {
      const image = new Image(); image.src = src; await image.decode()
      const w = image.naturalWidth, h = image.naturalHeight
      const canvas = document.createElement('canvas'); canvas.width = w; canvas.height = h
      const context = canvas.getContext('2d'); context.drawImage(image, 0, 0)
      const alpha = context.getImageData(0, 0, w, h).data
      const clear = (x, y) => alpha[(y * w + x) * 4 + 3] < 128
      const run = (start, step, limit, probe) => { let p = start; while (p + step >= 0 && p + step < limit && probe(p + step)) p += step; return p }
      const row = h >> 1, columns = [Math.floor(w * 0.3), Math.floor(w * 0.7)]
      const left = run(w >> 1, -1, w, x => clear(x, row)), right = run(w >> 1, 1, w, x => clear(x, row))
      const top = Math.min(...columns.map(c => run(row, -1, h, y => clear(c, y))))
      const bottom = Math.max(...columns.map(c => run(row, 1, h, y => clear(c, y))))
      // The hole's corner radius, from how far in along the diagonal its arc starts:
      // a circle of radius r meets the diagonal r(1 - 1/√2) in from the corner.
      let inset = 0
      while (inset < 400 && clear(left + inset, top + inset)) inset++
      while (inset < 400 && !clear(left + inset, top + inset)) inset++
      const radius = inset / (1 - Math.SQRT1_2)
      // The hole's own shape, as a mask: every pixel not fully covered that connects to the
      // middle, grown a few pixels to run under the bezel's soft inner edge. Corners need not
      // match each other (the iPhone Duo's outer display is rounder on one side).
      const open = new Uint8Array(w * h), stack = [(row * w) + (w >> 1)]
      while (stack.length) {
        const i = stack.pop()
        if (open[i] || alpha[i * 4 + 3] > 250) continue
        open[i] = 1
        const x = i % w, y = (i - x) / w
        if (x > 0) stack.push(i - 1); if (x < w - 1) stack.push(i + 1)
        if (y > 0) stack.push(i - w); if (y < h - 1) stack.push(i + w)
      }
      const mask = context.createImageData(w, h)
      const grow = 6
      for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
        if (!open[y * w + x]) continue
        for (let dy = -grow; dy <= grow; dy += grow) for (let dx = -grow; dx <= grow; dx += grow) {
          const xx = x + dx, yy = y + dy
          if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue
          mask.data[(yy * w + xx) * 4 + 3] = 255
        }
      }
      context.clearRect(0, 0, w, h); context.putImageData(mask, 0, 0)
      return { w, h, mask: canvas.toDataURL('image/png'), screen: { x: left, y: top, w: right - left + 1, h: bottom - top + 1, radius } }
    }, url(bezelFile(bezel)))
  }
  await page.close()
  for (const [name, bezel] of Object.entries(measured)) {
    const file = path.join(build, 'bezels', `${name}-mask.png`)
    writeFileSync(file, Buffer.from(bezel.mask.split(',')[1], 'base64'))
    bezel.mask = file
  }
  return measured
}

// Headlines are set in a book face, as on a scroll; the line under them in the system face.
const serif = {
  'zh-Hans': '"Songti SC"', 'zh-Hant': '"Songti TC"', ja: '"Hiragino Mincho ProN"', ko: '"AppleMyungjo"',
  th: '"Sukhumvit Set"', hi: '"Kohinoor Devanagari"',
}
const sans = {
  'zh-Hans': '"PingFang SC"', 'zh-Hant': '"PingFang TC"', ja: '"Hiragino Sans"', ko: '"Apple SD Gothic Neo"',
  th: '"Sukhumvit Set"', hi: '"Kohinoor Devanagari"',
}
const words = (lang, key) => copy[lang]?.[key] ?? copy.en[key]

function poster(lang, slide, [W, H], bezels) {
  const landscape = W > H
  const [title, sub] = words(lang, slide.copy)
  const head = `"New York",${serif[lang] ?? ''}${serif[lang] ? ',' : ''}"Songti SC",serif`
  const body = `"SF Pro Text",-apple-system,${sans[lang] ?? ''}${sans[lang] ? ',' : ''}"PingFang SC",sans-serif`
  const unit = landscape ? H / 100 : W / 100 // 1u: 1% of the short side
  const devices = slide.devices.map(device => {
    const bezel = bezels[device.bezel]
    const boxW = device.box.w / 100 * W, boxH = device.box.h / 100 * H
    const scale = Math.min(boxW / bezel.w, boxH / bezel.h)
    const width = bezel.w * scale, height = bezel.h * scale
    const left = device.box.x / 100 * W + (boxW - width) / 2, top = device.box.y / 100 * H + (boxH - height) / 2
    // The screen runs a little under the bezel, so the hole's soft edge never shows white.
    const bleed = 4 / scale, s = bezel.screen
    const pct = (v, of) => `${(v / of) * 100}%`
    // The capture is cut to the hole's own shape (measureBezels), so no corner shows past the bezel.
    return `<div class="device" style="left:${left}px;top:${top}px;width:${width}px;height:${height}px">
      <div class="hole" style="-webkit-mask-image:url('${url(bezel.mask)}');mask-image:url('${url(bezel.mask)}')">
      <img class="screen" src="${url(raw(lang, device.from, device.scene))}" style="left:${pct(s.x - bleed, bezel.w)};top:${pct(s.y - bleed, bezel.h)};
        width:${pct(s.w + 2 * bleed, bezel.w)};height:${pct(s.h + 2 * bleed, bezel.h)}"></div>
      <img class="bezel" src="${url(bezelFile(device.bezel))}"></div>`
  }).join('')
  const icon = slide.icon
    ? `<div class="brand"><img src="${url(path.join(assets, 'app-icon.png'))}"><span>${lang.startsWith('zh') ? '翰墨' : 'Hanmo 翰墨'}</span></div>` : ''
  return `<!doctype html><html lang="${lang}"><head><meta charset="utf-8"><style>
    *{box-sizing:border-box;margin:0}
    body{width:${W}px;-webkit-font-smoothing:antialiased}
    .page{position:relative;width:${W}px;height:${H}px;overflow:hidden;color:#1f1b16;
      background:radial-gradient(120% 70% at 50% 0%,#fbf8f1 0%,#f1ece1 60%,#e9e2d3 100%)}
    header{position:absolute;left:0;right:0;top:${landscape ? 6 : 5.5}%;text-align:center;padding:0 ${landscape ? 14 : 8}%;z-index:2}
    h1,p{word-break:auto-phrase;text-wrap:balance}
    h1{font-family:${head};font-size:${(landscape ? 6.8 : 7.6) * unit}px;font-weight:600;letter-spacing:.01em;line-height:1.15}
    p{font-family:${body};margin-top:${2 * unit}px;font-size:${(landscape ? 2.8 : 3.4) * unit}px;font-weight:400;line-height:1.4;color:#756b5d}
    .brand{display:inline-flex;align-items:center;gap:${1.4 * unit}px;margin-bottom:${2.6 * unit}px;
      font-family:${head};font-size:${3.2 * unit}px;font-weight:600;color:#3a332a}
    .brand img{width:${7 * unit}px;height:${7 * unit}px;border-radius:22.4%;box-shadow:0 ${0.3 * unit}px ${1 * unit}px rgba(60,40,20,.18)}
    .device{position:absolute;z-index:1;filter:drop-shadow(0 ${1.4 * unit}px ${2.8 * unit}px rgba(70,50,25,.16))}
    .device img{position:absolute;display:block}
    .screen{object-fit:cover;object-position:top}
    .bezel{left:0;top:0;width:100%;height:100%}
    .hole{position:absolute;inset:0;-webkit-mask-size:100% 100%;mask-size:100% 100%}
  </style></head><body><section class="page">
    <header>${icon}<h1>${title}</h1><p>${sub}</p></header>${devices}</section><script>
    // A long headline moves the devices down, so they never run into the text, and shrinks
    // them about the page's middle, so they keep their bottom edge.
    for (const page of document.querySelectorAll('.page')) {
      const header = page.querySelector('header').getBoundingClientRect().bottom - page.getBoundingClientRect().top
      const items = [...page.querySelectorAll('.device')]
      const top = Math.min(...items.map(item => item.offsetTop))
      const bottom = Math.max(...items.map(item => item.offsetTop + item.offsetHeight))
      const newTop = Math.max(top, header + ${3 * unit})
      if (newTop === top) continue
      const limit = Math.max(bottom, page.clientHeight - ${3 * unit})
      const scale = Math.min(1, (limit - newTop) / (bottom - top)), middle = page.clientWidth / 2
      for (const item of items) {
        const left = middle + (item.offsetLeft - middle) * scale, y = newTop + (item.offsetTop - top) * scale
        item.style.transformOrigin = '0 0'
        item.style.transform = 'translate(' + (left - item.offsetLeft) + 'px,' + (y - item.offsetTop) + 'px) scale(' + scale + ')'
      }
    }
  </script></body></html>`
}

const bezels = await measureBezels()
writeFileSync(path.join(build, 'bezels.json'), JSON.stringify(bezels, null, 1))
for (const lang of langs) for (const name of names) {
  const target = targets[name]
  const missing = target.slides.flatMap(s => s.devices).map(d => raw(lang, d.from, d.scene)).filter(f => !existsSync(f))
  if (missing.length) { console.log(`skip ${lang}/${name}: ${missing.length} captures missing`); continue }
  const outDir = path.join(root, lang, name)
  rmSync(outDir, { recursive: true, force: true })
  mkdirSync(outDir, { recursive: true })
  for (const [i, slide] of target.slides.entries()) {
    // A set can mix sizes: the iPhone Duo's takes both displays, upright and on their side.
    const [W, H] = slide.size ?? target.size
    const html = path.join(build, 'pages', `${name}-${lang}-${i}.html`)
    writeFileSync(html, poster(lang, slide, [W, H], bezels))
    const page = await browser.newPage({ viewport: { width: W, height: H }, deviceScaleFactor: 1 })
    await page.goto(url(html), { waitUntil: 'networkidle' })
    await page.evaluate(() => document.fonts.ready)
    const tmp = path.join(build, `tmp-${lang}-${name}-${i}.png`)
    await (await page.$('section.page')).screenshot({ path: tmp })
    const out = path.join(outDir, `${String(i + 1).padStart(2, '0')}-${slide.id}.png`)
    execFileSync(ffmpeg, ['-v', 'error', '-y', '-i', tmp, '-vf', `scale=${W}:${H},format=rgb24`, '-frames:v', '1', out])
    rmSync(tmp)
    console.log(path.relative(root, out))
    await page.close()
  }
}
await browser.close()
