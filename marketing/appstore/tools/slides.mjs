// Every store screenshot, by set: a copy key (tools/copy.json) and the devices on it. Each device
// is one of Apple's product bezels (tools/assets), straight on, with a raw capture in its screen.
// Boxes are percentages of the poster; the bezel is fitted into its box and centered.
// `scene` is a raw capture in build/raw/<lang>/<from ?? set>/<scene>.png (see capture.sh).

const device = (bezel, scene, box, extra = {}) => ({ bezel, scene, box, ...extra })
const iphone = (scene, box) => device('iphone-18-pro-max-silver', scene, box, { from: 'iphone' })
const ipad = (scene, box) => device('ipad-pro-13-silver', scene, box, { from: 'ipad' })
const folded = (scene, box) => device('iphone-duo-star-white-closed', scene, box, { from: 'duo-outer' })
// The open iPhone Duo on its side: Apple's upright bezel turned a quarter counter-clockwise.
const open = (scene, box) => device('iphone-duo-star-white-open', scene, box, { from: 'duo-upright' })
const openWide = (scene, box) => device('iphone-duo-star-white-open-landscape', scene, box, { from: 'duo-inner' })

const PHONE = { x: 6, y: 25, w: 88, h: 71 }
const IPAD = { x: 6, y: 25, w: 88, h: 71 }
const COVER = { x: 6, y: 26, w: 88, h: 70 }
const WIDE = { x: 7, y: 28, w: 86, h: 67 }
// The iPhone Duo's sizes: the outer display upright and the inner one on its side.
const OUTER = [1398, 2034]
const INNER_WIDE = [2853, 2007]
const INNER = [2007, 2853]
const UPRIGHT = { x: 7, y: 25, w: 86, h: 71 }

const portraitSlides = (dev, box) => [
  { id: 'gallery', copy: 'hero', icon: true, devices: [dev('gallery', box)] },
  { id: 'desk', copy: 'desk', devices: [dev('desk', box)] },
  { id: 'ink', copy: 'ink', devices: [dev('ink', box)] },
  { id: 'paper', copy: 'paper', devices: [dev('paper', box)] },
  { id: 'replay', copy: 'replay', devices: [dev('replay', box)] },
  { id: 'surface', copy: 'surface', devices: [dev('surface', box)] },
  { id: 'brush', copy: 'brush', devices: [dev('brush', box)] },
  { id: 'share', copy: 'share', devices: [dev('share', box)] },
]

export const targets = {
  'iphone-6.9': { size: [1320, 2868], slides: portraitSlides(iphone, PHONE) },
  'iphone-6.3': { size: [1206, 2622], slides: portraitSlides(iphone, PHONE) },
  'ipad-13': { size: [2064, 2752], slides: portraitSlides(ipad, IPAD) },
  // One set for iPhone Duo: App Store Connect takes both displays in it, upright and on their
  // side, up to ten. Each screenshot shows the device in one posture only.
  'iphone-duo': {
    slides: [
      { id: 'open-gallery', copy: 'hero', icon: true, size: INNER_WIDE, devices: [openWide('gallery', WIDE)] },
      { id: 'open-desk', copy: 'duoOpen', size: INNER_WIDE, devices: [openWide('desk', WIDE)] },
      { id: 'upright-desk', copy: 'desk', size: INNER, devices: [open('desk', UPRIGHT)] },
      { id: 'cover-gallery', copy: 'duoCover', size: OUTER, devices: [folded('gallery', COVER)] },
      { id: 'open-replay', copy: 'replay', size: INNER_WIDE, devices: [openWide('replay', WIDE)] },
      { id: 'open-paper', copy: 'paper', size: INNER_WIDE, devices: [openWide('paper', WIDE)] },
      { id: 'upright-ink', copy: 'ink', size: INNER, devices: [open('ink', UPRIGHT)] },
      { id: 'cover-brush', copy: 'brush', size: OUTER, devices: [folded('brush', COVER)] },
      { id: 'open-surface', copy: 'surface', size: INNER_WIDE, devices: [openWide('surface', WIDE)] },
    ],
  },
}

export const languages = ['zh-Hans', 'en', 'zh-Hant', 'ja', 'ko', 'de', 'fr', 'es', 'it', 'nl', 'pl', 'pt-BR',
  'ru', 'uk', 'tr', 'th', 'vi', 'id', 'hi']
