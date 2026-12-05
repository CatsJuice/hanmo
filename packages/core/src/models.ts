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
];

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
  const k = 0.04 * Math.pow(27, ink.concentration);
  const a = absorbance(ink.color.rgb);
  return [a[0] * k, a[1] * k, a[2] * k];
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

export type GuideStyle = 'none' | 'grid' | 'tian' | 'mi' | 'jiugong';

export const GUIDE_STYLES: { id: GuideStyle; name: string; index: number }[] = [
  { id: 'none', name: '无', index: 0 },
  { id: 'grid', name: '方格', index: 1 },
  { id: 'tian', name: '田字格', index: 2 },
  { id: 'mi', name: '米字格', index: 3 },
  { id: 'jiugong', name: '九宫格', index: 4 },
];

export const guideIndex = (s: GuideStyle) => GUIDE_STYLES.find((g) => g.id === s)?.index ?? 0;

export interface GuideConfig {
  style: GuideStyle;
  rows: number;
  cols: number;
  /** 四周留白，占短边的比例 */
  margin: number;
}

export const defaultGuide = (): GuideConfig => ({ style: 'none', rows: 4, cols: 3, margin: 0.06 });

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

/** A picture of the given pixel size laid whole on the middle of the sheet, as large as fits. */
export function fitCopybook(pixelW: number, pixelH: number, sheetWidthCM: number, sheetHeightCM: number): Copybook {
  const aspect = pixelH / Math.max(1, pixelW);
  return { cx: 0.5, cy: 0.5, width: Math.min(1, sheetHeightCM / sheetWidthCM / aspect), aspect, rotation: 0, opacity: 0.5, rev: crypto.randomUUID() };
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
    id: crypto.randomUUID(),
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
export function simulationSize(widthCM: number, heightCM: number, maxPixels = 4_200_000) {
  const ppc = Math.min(40, Math.sqrt(maxPixels / (widthCM * heightCM)));
  return { width: Math.round(widthCM * ppc), height: Math.round(heightCM * ppc), pxPerCM: ppc };
}
