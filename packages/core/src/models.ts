// Port of apps/ios/Hanmo/Models/Models.swift. Keep the presets in step with the Swift ones.

export type Vec2 = [number, number];
export type Vec3 = [number, number, number];

export interface RGB {
  r: number;
  g: number;
  b: number;
}

export const rgb = (r: number, g: number, b: number): RGB => ({ r, g, b });

/** Beer–Lambert absorbance of a full-strength layer of this colour over white. */
export function absorbance(c: RGB): Vec3 {
  return [-Math.log(Math.max(c.r, 0.03)), -Math.log(Math.max(c.g, 0.03)), -Math.log(Math.max(c.b, 0.03))];
}

export function cssColor(c: RGB, alpha = 1): string {
  const f = (v: number) => Math.round(Math.min(1, Math.max(0, v)) * 255);
  return alpha >= 1 ? `rgb(${f(c.r)} ${f(c.g)} ${f(c.b)})` : `rgb(${f(c.r)} ${f(c.g)} ${f(c.b)} / ${alpha})`;
}

export function hexToRGB(hex: string): RGB {
  const n = parseInt(hex.replace('#', ''), 16);
  return rgb(((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255);
}

export function rgbToHex(c: RGB): string {
  const f = (v: number) => Math.round(Math.min(1, Math.max(0, v)) * 255).toString(16).padStart(2, '0');
  return `#${f(c.r)}${f(c.g)}${f(c.b)}`;
}

// MARK: Ink

export interface InkColor {
  id: string;
  name: string;
  rgb: RGB;
}

export const INK_COLORS: InkColor[] = [
  { id: 'xuan', name: '玄墨', rgb: rgb(0.07, 0.065, 0.06) },
  { id: 'songyan', name: '松烟', rgb: rgb(0.07, 0.085, 0.11) },
  { id: 'zhusha', name: '朱砂', rgb: rgb(0.8, 0.17, 0.1) },
  { id: 'huaqing', name: '花青', rgb: rgb(0.13, 0.25, 0.42) },
  { id: 'zheshi', name: '赭石', rgb: rgb(0.52, 0.27, 0.14) },
  { id: 'shilv', name: '石绿', rgb: rgb(0.16, 0.45, 0.36) },
  { id: 'tenghuang', name: '藤黄', rgb: rgb(0.9, 0.68, 0.12) },
  { id: 'nijin', name: '泥金', rgb: rgb(0.83, 0.65, 0.2) },
];

/** 泥金: gold powder in glue. It lies on the paper as a film of metal instead of dyeing it. */
export const GOLD_INK = INK_COLORS[INK_COLORS.length - 1];
/** What a unit of gold adds to the brush's `pigment`, which is how the hairs and the water show it. */
export const GOLD_PIGMENT = absorbance(GOLD_INK.rgb);

export interface InkSettings {
  color: InkColor;
  /** 0 = 很慢（久湿、洇得开） … 1 = 很快 */
  drying: number;
  /** 0 = 淡墨 … 1 = 浓墨 */
  concentration: number;
}

export const defaultInk = (): InkSettings => ({ color: INK_COLORS[0], drying: 0.45, concentration: 0.85 });

/** Pigment strength of the ink in the pool (absorbance × concentration). */
export function inkPigment(ink: InkSettings): Vec3 {
  const m = inkMetal(ink);
  if (m > 0) return [GOLD_PIGMENT[0] * m, GOLD_PIGMENT[1] * m, GOLD_PIGMENT[2] * m];
  const k = 0.04 * Math.pow(27, ink.concentration);
  const a = absorbance(ink.color.rgb);
  return [a[0] * k, a[1] * k, a[2] * k];
}

/** Gold in the ink of the pool: 0 for every ink but 泥金, about 1 for one ground thick. */
export function inkMetal(ink: InkSettings): number {
  return ink.color.id === GOLD_INK.id ? 0.35 + 0.75 * ink.concentration : 0;
}

/** Water evaporation, units of water per second. */
export function inkEvaporation(ink: InkSettings): number {
  return 0.04 * Math.pow(50, ink.drying);
}

// MARK: Paper

export interface PaperKind {
  id: string;
  name: string;
  detail: string;
  tint: RGB;
  guide: RGB;
  /** 0…1：吸水 / 洇墨程度 */
  absorbency: number;
  /** 0…1：纸面粗糙度，影响飞白 */
  grain: number;
  /** 0…1：行笔的涩感 */
  friction: number;
  /** 可见纤维强度 */
  fiber: number;
  /** 洒金 */
  flecks: number;
}

export const PAPERS: PaperKind[] = [
  { id: 'sheng', name: '生宣', detail: '吸水极强，墨分五色，易洇', tint: rgb(0.955, 0.945, 0.915), guide: rgb(0.72, 0.2, 0.15), absorbency: 1.0, grain: 0.55, friction: 0.62, fiber: 0.7, flecks: 0 },
  { id: 'banshu', name: '半熟宣', detail: '略洇，行笔顺而不滑', tint: rgb(0.95, 0.935, 0.895), guide: rgb(0.72, 0.2, 0.15), absorbency: 0.42, grain: 0.42, friction: 0.45, fiber: 0.5, flecks: 0 },
  { id: 'shu', name: '熟宣', detail: '不洇不走墨，线条清晰', tint: rgb(0.94, 0.925, 0.875), guide: rgb(0.72, 0.2, 0.15), absorbency: 0.07, grain: 0.25, friction: 0.25, fiber: 0.3, flecks: 0 },
  { id: 'maobian', name: '毛边纸', detail: '竹浆练习纸，涩而易出飞白', tint: rgb(0.9, 0.83, 0.64), guide: rgb(0.7, 0.22, 0.14), absorbency: 0.6, grain: 0.8, friction: 0.8, fiber: 0.9, flecks: 0 },
  { id: 'sajin', name: '洒金红宣', detail: '熟宣加工，喜庆题字', tint: rgb(0.74, 0.13, 0.1), guide: rgb(0.93, 0.76, 0.36), absorbency: 0.1, grain: 0.3, friction: 0.3, fiber: 0.25, flecks: 1 },
];

export const findPaper = (id: string): PaperKind => PAPERS.find((p) => p.id === id) ?? PAPERS[0];

export interface PaperSize {
  name: string;
  widthCM: number;
  heightCM: number;
}

export const PAPER_SIZES: PaperSize[] = [
  { name: '小品', widthCM: 33, heightCM: 33 },
  { name: '四尺六开', widthCM: 46, heightCM: 34 },
  { name: '斗方', widthCM: 50, heightCM: 50 },
  { name: '四尺三开', widthCM: 69, heightCM: 46 },
  { name: '四尺四开', widthCM: 34, heightCM: 69 },
  { name: '条幅', widthCM: 34, heightCM: 100 },
  { name: '横披', widthCM: 100, heightCM: 34 },
];

export type GuideStyle = 'none' | 'grid' | 'tian' | 'mi' | 'jiugong' | 'huigong';

export const GUIDE_STYLES: { id: GuideStyle; name: string; index: number }[] = [
  { id: 'none', name: '无', index: 0 },
  { id: 'grid', name: '方格', index: 1 },
  { id: 'tian', name: '田字格', index: 2 },
  { id: 'mi', name: '米字格', index: 3 },
  { id: 'jiugong', name: '九宫格', index: 4 },
  { id: 'huigong', name: '回宫格', index: 5 },
];

export const guideIndex = (s: GuideStyle) => GUIDE_STYLES.find((g) => g.id === s)?.index ?? 0;

/** How the guide cells take up the sheet: stretched to fill it, or kept square. */
export type GuideFit = 'stretch' | 'square';

export const GUIDE_FITS: { id: GuideFit; name: string }[] = [
  { id: 'stretch', name: '拉伸铺满' },
  { id: 'square', name: '正方格' },
];

export interface GuideConfig {
  style: GuideStyle;
  rows: number;
  cols: number;
  /** 四周留白，占短边的比例 */
  margin: number;
  /** Works saved before square cells came in have none of the three below. */
  fit?: GuideFit;
  /** With square cells, as many rows as fit the sheet, and `rows` is not used. */
  autoRows?: boolean;
  /** 格间距 in centimetres. */
  gap?: number;
}

export const GUIDE_COUNT = { min: 1, max: 40 };
export const GUIDE_MARGIN = { min: 0, max: 0.25 };
export const GUIDE_GAP = { min: 0, max: 10 };

export const defaultGuide = (): GuideConfig => ({ style: 'none', rows: 4, cols: 3, margin: 0.06 });

/** Where a sheet's guide cells lie, as fractions of the sheet's width and height. */
export interface GuideLayout {
  rows: number;
  cols: number;
  /** The top left of the first cell. */
  x: number;
  y: number;
  /** One cell's size. */
  cellW: number;
  cellH: number;
  /** The space between two cells. */
  gapW: number;
  gapH: number;
  /** One cell's size in centimetres. */
  cellWCM: number;
  cellHCM: number;
}

/** Where the cells lie on a sheet of this size, or null if they would be too small to see. */
export function guideLayout(guide: GuideConfig, widthCM: number, heightCM: number): GuideLayout | null {
  const cols = Math.round(guide.cols);
  if (!(widthCM > 0) || !(heightCM > 0) || cols <= 0) return null;
  const m = guide.margin * Math.min(widthCM, heightCM);
  const iw = widthCM - 2 * m, ih = heightCM - 2 * m;
  const gap = Math.max(0, guide.gap ?? 0);
  let rows = Math.max(1, Math.round(guide.rows));
  let cw = (iw - (cols - 1) * gap) / cols;
  let ch: number;
  if (guide.fit === 'square') {
    let s = cw;
    if (guide.autoRows) {
      rows = Math.floor((ih + gap) / (s + gap));
      if (rows < 1) {
        rows = 1;
        s = Math.min(cw, ih);
      }
    } else {
      s = Math.min(cw, (ih - (rows - 1) * gap) / rows);
    }
    cw = ch = s;
  } else {
    ch = (ih - (rows - 1) * gap) / rows;
  }
  if (!(cw > 0.2) || !(ch > 0.2)) return null;
  const gw = cols * cw + (cols - 1) * gap, gh = rows * ch + (rows - 1) * gap;
  return {
    rows,
    cols,
    x: (widthCM - gw) / 2 / widthCM,
    y: (heightCM - gh) / 2 / heightCM,
    cellW: cw / widthCM,
    cellH: ch / heightCM,
    gapW: gap / widthCM,
    gapH: gap / heightCM,
    cellWCM: cw,
    cellHCM: ch,
  };
}

/** The cell under a point given as fractions of the sheet, null in a margin or a gap. */
export function guideCellAt(l: GuideLayout, px: number, py: number): { col: number; row: number } | null {
  const pw = l.cellW + l.gapW, ph = l.cellH + l.gapH;
  const c = Math.floor((px - l.x) / pw), r = Math.floor((py - l.y) / ph);
  if (c < 0 || r < 0 || c >= l.cols || r >= l.rows) return null;
  if (px - l.x - c * pw > l.cellW || py - l.y - r * ph > l.cellH) return null;
  return { col: c, row: r };
}

// MARK: Sheets

/** A whole sheet as it is laid: paper, size and guides. What 常用纸样 keep. */
export interface SheetSpec {
  paperID: string;
  widthCM: number;
  heightCM: number;
  guide: GuideConfig;
}

export const SHEET_SIZE = { min: 10, max: 300 };

export const defaultSheet = (): SheetSpec => ({
  paperID: 'sheng',
  widthCM: 46,
  heightCM: 34,
  guide: { style: 'mi', rows: 4, cols: 6, margin: 0.06, fit: 'square', autoRows: true, gap: 0 },
});

/** 常用纸样: a sheet the user keeps to lay again. */
export interface SheetPreset {
  id: string;
  name: string;
  spec: SheetSpec;
}

/** Ones that come with the app, ahead of the user's own. The same as on iOS. */
export const BUILT_IN_PRESETS: SheetPreset[] = [
  { id: '5E5E0001-0000-4000-8000-000000000001', name: '米字练习', spec: { paperID: 'sheng', widthCM: 46, heightCM: 34, guide: { style: 'mi', rows: 4, cols: 6, margin: 0.06, fit: 'square', autoRows: true, gap: 0 } } },
  { id: '5E5E0001-0000-4000-8000-000000000002', name: '小楷方格', spec: { paperID: 'shu', widthCM: 34, heightCM: 46, guide: { style: 'grid', rows: 12, cols: 10, margin: 0.07, fit: 'square', autoRows: true, gap: 0 } } },
  { id: '5E5E0001-0000-4000-8000-000000000003', name: '九宫斗方', spec: { paperID: 'banshu', widthCM: 50, heightCM: 50, guide: { style: 'jiugong', rows: 3, cols: 3, margin: 0.08, fit: 'stretch', autoRows: false, gap: 1 } } },
  { id: '5E5E0001-0000-4000-8000-000000000004', name: '回宫条幅', spec: { paperID: 'sheng', widthCM: 34, heightCM: 100, guide: { style: 'huigong', rows: 6, cols: 2, margin: 0.06, fit: 'square', autoRows: true, gap: 0 } } },
];

/** A guide with every field filled in, so two that draw the same compare the same. */
export const fullGuide = (g: GuideConfig): Required<GuideConfig> => ({
  style: g.style,
  rows: g.rows,
  cols: g.cols,
  margin: g.margin,
  fit: g.fit ?? 'stretch',
  autoRows: g.autoRows ?? false,
  gap: g.gap ?? 0,
});

export const sameSheet = (a: SheetSpec, b: SheetSpec) =>
  a.paperID === b.paperID && a.widthCM === b.widthCM && a.heightCM === b.heightCM && JSON.stringify(fullGuide(a.guide)) === JSON.stringify(fullGuide(b.guide));

// MARK: Copybook

/**
 * 字帖: a picture laid on the sheet under the ink, to write over. The picture itself is kept
 * beside the work; this says where it lies.
 */
export interface Copybook {
  /** Its centre on the sheet, as fractions of the sheet's width and height. */
  cx: number;
  cy: number;
  /** Its width, as a fraction of the sheet's width. */
  width: number;
  /** The picture's height over its width. */
  aspect: number;
  /** Radians, clockwise as seen on the sheet. */
  rotation: number;
  /** 0 = cannot be seen … 1 = covers the paper. */
  opacity: number;
  hidden?: boolean;
  /** Changes whenever the picture does. */
  rev?: string;
}

export const COPYBOOK_MIN_WIDTH = 0.05;
export const COPYBOOK_MAX_WIDTH = 8;

function makeUUID(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  const bytes = new Uint8Array(16);
  if (typeof crypto !== 'undefined' && typeof crypto.getRandomValues === 'function') {
    crypto.getRandomValues(bytes);
  } else {
    for (let i = 0; i < 16; i++) bytes[i] = Math.floor(Math.random() * 256);
  }
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

/** A picture of the given pixel size laid whole on the middle of the sheet, as large as fits. */
export function fitCopybook(pixelW: number, pixelH: number, sheetWidthCM: number, sheetHeightCM: number): Copybook {
  const aspect = Math.max(1, pixelH) / Math.max(1, pixelW);
  const fitted = Math.min(1, sheetHeightCM / Math.max(0.01, sheetWidthCM) / aspect);
  return {
    cx: 0.5,
    cy: 0.5,
    width: Math.max(COPYBOOK_MIN_WIDTH, Math.min(COPYBOOK_MAX_WIDTH, fitted)),
    aspect,
    rotation: 0,
    opacity: 0.5,
    rev: makeUUID(),
  };
}

/** Keeps a copybook where it can still be seen and got hold of. */
export function clampCopybook(c: Copybook): Copybook {
  const clamp = (v: number, a: number, b: number) => Math.min(b, Math.max(a, v));
  // Within half a turn either way.
  const turn = Math.PI * 2;
  const rotation = ((((c.rotation + Math.PI) % turn) + turn) % turn) - Math.PI;
  return { ...c, cx: clamp(c.cx, 0, 1), cy: clamp(c.cy, 0, 1), width: clamp(c.width, COPYBOOK_MIN_WIDTH, COPYBOOK_MAX_WIDTH), rotation, opacity: clamp(c.opacity, 0, 1) };
}

// MARK: Brush

export interface BrushKind {
  id: string;
  name: string;
  detail: string;
  /** 最大笔画宽度（厘米） */
  widthCM: number;
  /** 笔头出锋长度（厘米） */
  tuftCM: number;
  /** 0 = 硬（狼毫）… 1 = 软（羊毫） */
  softness: number;
  /** 蓄墨量系数 */
  capacity: number;
  hair: RGB;
  handle: RGB;
}

export const BRUSHES: BrushKind[] = [
  { id: 'xiaokai', name: '小楷', detail: '狼毫 · 劲挺，宜小字', widthCM: 0.5, tuftCM: 2.4, softness: 0.2, capacity: 0.8, hair: rgb(0.62, 0.42, 0.24), handle: rgb(0.78, 0.63, 0.38) },
  { id: 'zhongkai', name: '中楷', detail: '兼毫 · 刚柔相济', widthCM: 1.2, tuftCM: 3.6, softness: 0.5, capacity: 1.0, hair: rgb(0.86, 0.78, 0.62), handle: rgb(0.7, 0.52, 0.3) },
  { id: 'dakai', name: '大楷', detail: '羊毫 · 柔软蓄墨', widthCM: 2.3, tuftCM: 4.8, softness: 0.8, capacity: 1.2, hair: rgb(0.95, 0.93, 0.87), handle: rgb(0.42, 0.26, 0.15) },
  { id: 'dou', name: '斗笔', detail: '羊毫 · 榜书大字', widthCM: 4.5, tuftCM: 6.5, softness: 0.9, capacity: 1.4, hair: rgb(0.96, 0.94, 0.88), handle: rgb(0.25, 0.16, 0.11) },
];

export const findBrush = (id: string | null | undefined): BrushKind => BRUSHES.find((b) => b.id === id) ?? BRUSHES[1];

// MARK: Artwork

export interface Artwork {
  id: string;
  title: string;
  createdAt: number;
  updatedAt: number;
  paperID: string;
  widthCM: number;
  heightCM: number;
  guide: GuideConfig;
  /** Simulation texture size the saved ink layer was written at. */
  inkWidth: number;
  inkHeight: number;
  /** The folder this work is filed in; null on the top level. */
  folderID: string | null;
  /** How the ink was written is stored and can be played back from a blank sheet. */
  replayable?: boolean;
  /** 字帖: where the picture to write over lies, if the work has one. */
  copybook?: Copybook | null;
  /** 特效：雪. It snows on this work. Only works that come with the site have it: there is no
   *  way to turn it on here, and a copy of one is made without it. */
  snow?: SnowEffect | null;
  /** 装饰 printed on the paper, under the ink. As with snow, only works that come with the site
   *  have it: there is no way to choose it here. */
  decor?: Decor | null;
}

/** What colour 装饰 is printed in. */
export type DecorTone = 'gold' | 'ink' | 'vermilion' | 'white';

/** The decoration printed on a sheet (see Decor in apps/ios): one choice per slot. */
export interface Decor {
  /** 底纹 */
  ground?: string | null;
  /** 字底 */
  cell?: string | null;
  /** 边框 */
  edge?: string | null;
  /** 角花 */
  corner?: string | null;
  /** 天头地脚 */
  ends?: string | null;
  tone?: DecorTone;
}

/** 特效：雪, as a work keeps it. */
export interface SnowEffect {
  /** 0…1: how big the flakes are and how deep the snow can lie. */
  size: number;
  /** How full the drifts had grown when the work was last put away, 0…1. */
  fill?: number;
}

export interface WorkFolder {
  id: string;
  name: string;
  createdAt: number;
}

export function newArtwork(title: string, paperID: string, size: PaperSize, guide: GuideConfig): Artwork {
  const now = Date.now();
  return {
    id: makeUUID(),
    title,
    createdAt: now,
    updatedAt: now,
    paperID,
    widthCM: size.widthCM,
    heightCM: size.heightCM,
    guide,
    inkWidth: 0,
    inkHeight: 0,
    folderID: null,
  };
}

/**
 * Simulation resolution for a sheet of the given physical size. `maxPixels` is 4.2 M on iPad;
 * browsers get a smaller budget since six RGBA16F textures of this size are kept.
 */
export function simulationSize(widthCM: number, heightCM: number, maxPixels = 4_200_000, maxSide = Infinity) {
  const w = Math.max(1, widthCM), h = Math.max(1, heightCM);
  const ppc = Math.min(40, Math.sqrt(maxPixels / (w * h)), maxSide / Math.max(w, h));
  return { width: Math.max(1, Math.round(w * ppc)), height: Math.max(1, Math.round(h * ppc)), pxPerCM: ppc };
}
