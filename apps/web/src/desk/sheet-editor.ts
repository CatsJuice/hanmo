// 铺一张纸: the sheet drawn large on the desk, and everything about it beside (SheetEditor on
// iOS). Used to lay a new sheet from the gallery and to change the sheet on the desk.
import {
  BUILT_IN_PRESETS,
  findPaper,
  GUIDE_COUNT,
  GUIDE_FITS,
  GUIDE_GAP,
  GUIDE_MARGIN,
  GUIDE_STYLES,
  guideLayout,
  PAPER_SIZES,
  PAPERS,
  sameSheet,
  SHEET_SIZE,
  type GuideStyle,
  type SheetPreset,
  type SheetSpec,
} from '@hanmo/core';
import type { Rect } from '../gfx/compositor';
import type { UI } from '../gfx/ui';
import { alpha, button, dialog, menuItem, panelInk, popover, SANS, scroller, SERIF, textField, type C, type Look } from '../gfx/widgets';
import { clearArea } from '../insets';
import type { Desk } from '../prefs';
import { add, LCG_A, LCG_C, mul, shr, toNumber, u64 } from '../u64';
import { previewPictures, sheetSig, thumbnailPictures } from './sheet-pictures';
import { deletePreset, renamePreset, savePreset, userPresets } from './sheet-presets';

/** 朱砂, for what is chosen. */
const ACCENT: C = [0.74, 0.2, 0.12, 1];
const INSPECTOR_W = 384;

export interface SheetEditorOpts {
  open: boolean;
  title: string;
  spec: SheetSpec;
  onChange: (spec: SheetSpec) => void;
  desk: Desk;
  /** The button that takes the sheet. */
  confirm: string;
  onConfirm: () => void;
  onCancel: () => void;
  /** A line over the bottom of the preview, as when the sheet will be a new one. */
  warning?: string | null;
  /** A name for the work, asked for first. */
  name?: { value: string; placeholder: string; onChange: (v: string) => void };
}

interface EditorState {
  /** Width over height while 锁定比例 is on. */
  ratio: number | null;
  folded: Record<string, boolean>;
  /** While the corner is dragged: the size it started at and the scale it is drawn at. */
  drag: { w: number; h: number; scale: number } | null;
  pic: { sig: string; sprite: string; bitmap: ImageBitmap } | null;
  /** The picture being drawn, and the one wanted next. */
  drawing: string | null;
  wanted: { sig: string; spec: SheetSpec; side: number } | null;
  naming: string | null;
  renaming: { id: string; name: string } | null;
  menu: { id: string; name: string; anchor: Rect } | null;
  grid: { c: number; r: number } | null;
}

/** Centimetres as the editor shows them: whole numbers bare, others to a tenth. */
export const cm = (v: number) => {
  const r = Math.round(v * 10) / 10;
  return r === Math.round(r) ? String(r) : r.toFixed(1);
};

const clampSize = (v: number) => Math.min(SHEET_SIZE.max, Math.max(SHEET_SIZE.min, v));
const copy = (s: SheetSpec): SheetSpec => ({ ...s, guide: { ...s.guide } });

export function sheetEditor(ui: UI, key: string, o: SheetEditorOpts) {
  const shown = ui.spring(`${key}.shown`, o.open ? 1 : 0, { stiffness: 480, damping: 34 });
  const st = ui.state(key, (): EditorState => ({ ratio: null, folded: {}, drag: null, pic: null, drawing: null, wanted: null, naming: null, renaming: null, menu: null, grid: null }));
  if (!o.open && shown < 0.02) {
    // Closed: start afresh next time.
    st.ratio = null;
    st.drag = null;
    st.menu = null;
    return;
  }
  const look = o.desk.look;
  const ink = panelInk(look);
  const clear = clearArea(ui.width, ui.height);
  const W = Math.min(1120, clear.w - 24), H = Math.min(820, clear.h - 24);
  const x0 = clear.x + (clear.w - W) / 2, y0 = clear.y + (clear.h - H) / 2;

  ui.rect(`${key}.dim`, { x: 0, y: 0, w: ui.width, h: ui.height }, 0, { fill: [0, 0, 0, 0.32 * Math.min(1, shown)] });
  if (o.open) ui.region({ id: `${key}.backdrop`, x: 0, y: 0, w: ui.width, h: ui.height, onDown: () => true, onWheel: () => true });
  const k = 0.95 + 0.05 * shown;
  const frame = { x: x0 + (W * (1 - k)) / 2, y: y0 + (H * (1 - k)) / 2, w: W * k, h: H * k };
  ui.glass(key, frame, 24 * k, 'regular', look.night, { strength: Math.min(1, shown), tint: look.night ? [0.1, 0.1, 0.11, 0.82] : [1, 1, 1, 0.88] });
  if (shown < 0.6) {
    ui.wantsFrame = true;
    return;
  }
  ui.region({ id: `${key}.card`, ...frame, onDown: () => true });

  // The bar along the top: 取消, the title, and the button that takes the sheet.
  const barH = 60;
  button(ui, `${key}.cancel`, x0 + 14, y0 + 10, '取消', 'cancel', look, o.onCancel);
  const cw = button(ui, `${key}.ok`, 0, 0, o.confirm, 'primary', look, o.onConfirm, { dry: true });
  button(ui, `${key}.ok`, x0 + W - 14 - cw, y0 + 10, o.confirm, 'primary', look, o.onConfirm);
  ui.text(`${key}.title`, o.title, SERIF(17, 700), x0 + W / 2, y0 + 19, ink, { align: 'center' });
  ui.rect(`${key}.bar`, { x: x0, y: y0 + barH, w: W, h: 1 }, 0, { fill: alpha(ink, 0.1) });

  const bodyY = y0 + barH + 1, bodyH = H - barH - 1;
  const wide = W >= 760;
  const previewH = wide ? bodyH : Math.min(360, Math.max(220, bodyH * 0.4));
  const preview = wide ? { x: x0, y: bodyY, w: W - INSPECTOR_W, h: bodyH } : { x: x0, y: bodyY, w: W, h: previewH };
  const panel = wide ? { x: x0 + W - INSPECTOR_W, y: bodyY, w: INSPECTOR_W, h: bodyH } : { x: x0, y: bodyY + previewH, w: W, h: bodyH - previewH };

  drawPreview(ui, key, preview, o, st);
  if (wide) ui.rect(`${key}.split`, { x: panel.x, y: panel.y, w: 1, h: panel.h }, 0, { fill: alpha(ink, 0.1) });
  else ui.rect(`${key}.split`, { x: panel.x, y: panel.y, w: panel.w, h: 1 }, 0, { fill: alpha(ink, 0.1) });

  // Everything about the sheet, scrolling under itself.
  const pad = 18;
  const content = (x: number, y: number, w: number) => inspector(ui, key, x, y, w, o, st, look);
  const contentH = ui.measure(() => content(0, 0, panel.w - 2 * pad));
  const { offset } = scroller(ui, `${key}.panel`, panel, contentH + 24);
  ui.pushClip({ x: panel.x + 1, y: panel.y + 1, w: panel.w - 1, h: panel.h - 2 });
  content(panel.x + pad, panel.y - offset, panel.w - 2 * pad);
  ui.popClip();

  // 存为常用, 重命名 and a preset's menu.
  presetDialogs(ui, key, o, st, look);
}

// MARK: Preview

function drawPreview(ui: UI, key: string, r: Rect, o: SheetEditorOpts, st: EditorState) {
  const spec = o.spec;
  ui.pushClip(r);
  ui.op({ kind: 'desk', key: `${key}.wood`, rect: r, material: o.desk.material, layout: { w: r.w, h: r.h }, name: `sheet-editor:${o.desk.id}:${o.desk.dark}` });
  const pad = r.w < 500 ? 44 : 64;
  const fit = Math.min((r.w - 2 * pad) / spec.widthCM, (r.h - 2 * pad) / spec.heightCM);
  const scale = Math.max(0.1, st.drag?.scale ?? fit);
  const sw = spec.widthCM * scale, sh = spec.heightCM * scale;
  const cx = r.x + r.w / 2, cy = r.y + r.h / 2;
  const sheet = { x: cx - sw / 2, y: cy - sh / 2, w: sw, h: sh };
  // Drawn a little larger than shown, in steps, so a drag does not ask for a new size of picture
  // at every point.
  const dpr = ui.sprites.dpr;
  const side = Math.min(1600, Math.max(320, Math.ceil((Math.max(sw, sh) * dpr) / 160) * 160));
  want(ui, st, spec, side);

  const tint = findPaper(spec.paperID).tint;
  ui.rect(`${key}.sheet.bg`, sheet, 0, { fill: [tint.r, tint.g, tint.b, 1], shadow: { dx: 0, dy: 6, blur: 14, color: [0, 0, 0, 0.35] } });
  if (st.pic) ui.spriteIn(`${key}.sheet.pic`, ui.sprites.image(st.pic.sprite, st.pic.bitmap), sheet);

  // Its measurements.
  measure(ui, `${key}.mw`, `${cm(spec.widthCM)} cm`, cx, sheet.y - 20, 0);
  measure(ui, `${key}.mh`, `${cm(spec.heightCM)} cm`, sheet.x + sw + 22, cy, -Math.PI / 2);

  // The corner to drag.
  const hx = sheet.x + sw, hy = sheet.y + sh;
  const held = !!ui.pressing(`${key}.corner`) || ui.hover === `${key}.corner`;
  const kr = held ? 13 : 12;
  ui.rect(`${key}.corner.dot`, { x: hx - kr, y: hy - kr, w: 2 * kr, h: 2 * kr }, kr, { fill: [1, 1, 1, 1], stroke: ACCENT, strokeWidth: 2, shadow: { dx: 0, dy: 1, blur: 3, color: [0, 0, 0, 0.3] } });
  ui.region({
    id: `${key}.corner`,
    x: hx - 22,
    y: hy - 22,
    w: 44,
    h: 44,
    circle: true,
    cursor: 'nwse-resize',
    onDown: () => {
      st.drag = { w: spec.widthCM, h: spec.heightCM, scale };
      return true;
    },
    onMove: (p) => {
      const d = st.drag;
      if (!d) return;
      // The sheet stays centred, so the corner moves half as far as the sheet grows.
      const dx = p.x - p.startX, dy = p.y - p.startY;
      let w = clampSize(Math.round(d.w + (2 * dx) / d.scale));
      let h = clampSize(Math.round(d.h + (2 * dy) / d.scale));
      if (st.ratio) {
        if (Math.abs(dx) >= Math.abs(dy)) h = clampSize(Math.round(w / st.ratio));
        else w = clampSize(Math.round(h * st.ratio));
      }
      if (w !== spec.widthCM || h !== spec.heightCM) o.onChange({ ...copy(spec), widthCM: w, heightCM: h });
    },
    onUp: () => (st.drag = null),
    onCancel: () => (st.drag = null),
  });

  if (o.warning) {
    const style = SANS(13);
    const tw = ui.sprites.measure(o.warning, style).width + 28;
    const wr = { x: cx - tw / 2, y: r.y + r.h - 46, w: tw, h: 32 };
    ui.rect(`${key}.warn.bg`, wr, 16, { fill: o.desk.look.night ? [0.12, 0.12, 0.13, 0.9] : [1, 1, 1, 0.92], shadow: { dx: 0, dy: 2, blur: 6, color: [0, 0, 0, 0.15] } });
    ui.text(`${key}.warn`, o.warning, style, cx, wr.y + 7, panelInk(o.desk.look), { align: 'center' });
  }
  ui.popClip();
}

/** Asks for the picture of the sheet, one at a time: the latest asked for is drawn next. */
function want(ui: UI, st: EditorState, spec: SheetSpec, side: number) {
  const sig = `${sheetSig(spec)}|${side}`;
  if (st.pic?.sig === sig || st.drawing === sig) {
    st.wanted = null;
    return;
  }
  st.wanted = { sig, spec: copy(spec), side };
  if (st.drawing) return;
  const next = () => {
    const w = st.wanted;
    if (!w) return;
    st.wanted = null;
    st.drawing = w.sig;
    void previewPictures
      .picture(w.spec, w.side)
      .catch(() => null)
      .then((bitmap) => {
        st.drawing = null;
        if (bitmap) {
          if (st.pic) {
            ui.sprites.drop(st.pic.sprite);
            st.pic.bitmap.close();
          }
          st.pic = { sig: w.sig, sprite: `sheet-editor.pic.${w.sig}`, bitmap };
        }
        ui.onInvalidate();
        next();
      });
  };
  next();
}

/** A measurement in a dark capsule, centred on `cx`, `cy`, turned by `rotate`. */
function measure(ui: UI, key: string, str: string, cx: number, cy: number, rotate: number) {
  const style = SANS(12.5, 500);
  const sp = ui.sprites.text(str, style);
  const w = sp.advance + 16, h = 22;
  ui.rect(`${key}.bg`, { x: cx - w / 2, y: cy - h / 2, w, h }, h / 2, { fill: [0, 0, 0, 0.5], rotate });
  const tw = sp.w, th = sp.h;
  ui.op({ kind: 'sprite', key, sprite: sp, rect: { x: cx - tw / 2, y: cy - th / 2, w: tw, h: th }, style: { tint: [1, 1, 1, 1], rotate } });
}

// MARK: Inspector

function inspector(ui: UI, key: string, x: number, y: number, w: number, o: SheetEditorOpts, st: EditorState, look: Look) {
  const spec = o.spec;
  const set = (next: SheetSpec) => o.onChange(next);
  let cy = y;
  if (o.name) {
    cy += 16;
    cy += textField(ui, `${key}.name`, {
      x,
      y: cy,
      w,
      value: o.name.value,
      placeholder: o.name.placeholder,
      style: SERIF(16),
      color: panelInk(look),
      boxed: true,
      look,
      onChange: o.name.onChange,
      onSubmit: o.onConfirm,
    });
    cy += 2;
  }

  // 常用
  cy += section(ui, `${key}.s.presets`, '常用', '', x, cy, w, st, look, (sy) => presetGrid(ui, key, x, sy, w, o, st, look));

  // 纸质
  const paper = findPaper(spec.paperID);
  cy += section(ui, `${key}.s.paper`, '纸质', paper.detail, x, cy, w, st, look, (sy) => {
    // All in a row, a little narrower on a small screen.
    const gap = 10, cols = PAPERS.length;
    const sw = Math.min(58, (w - gap * (cols - 1)) / cols);
    PAPERS.forEach((p, i) => {
      const px = x + (i % cols) * (sw + gap), py = sy + 4 + Math.floor(i / cols) * 74;
      const selected = p.id === spec.paperID;
      const kk = `${key}.paper.${p.id}`;
      ui.spriteIn(`${kk}.sw`, swatch(ui, p.id), { x: px, y: py, w: sw, h: 44 });
      ui.rect(`${kk}.edge`, { x: px, y: py, w: sw, h: 44 }, 7, { stroke: alpha(panelInk(look), 0.15), strokeWidth: 1 });
      if (selected) ui.rect(`${kk}.sel`, { x: px - 4, y: py - 4, w: sw + 8, h: 52 }, 10, { stroke: ACCENT, strokeWidth: 2 });
      ui.text(`${kk}.name`, p.name, SANS(12.5, selected ? 600 : 400), px + sw / 2, py + 51, panelInk(look), { align: 'center' });
      ui.region({ id: kk, x: px - 4, y: py - 4, w: sw + 8, h: 74, cursor: 'pointer', onClick: () => set({ ...copy(spec), paperID: p.id }) });
    });
    return Math.ceil(PAPERS.length / cols) * 74;
  });

  // 尺寸
  cy += section(ui, `${key}.s.size`, '尺寸', `${cm(spec.widthCM)} × ${cm(spec.heightCM)} 厘米`, x, cy, w, st, look, (sy) => {
    let yy = sy;
    yy += flowChips(
      ui,
      `${key}.sizes`,
      x,
      yy,
      w,
      PAPER_SIZES.map((s) => ({
        label: s.name,
        selected: s.widthCM === spec.widthCM && s.heightCM === spec.heightCM,
        onClick: () => {
          set({ ...copy(spec), widthCM: s.widthCM, heightCM: s.heightCM });
          if (st.ratio) st.ratio = s.widthCM / s.heightCM;
        },
      })),
      look,
    );
    yy += 8;
    const half = (w - 8) / 2;
    scrubField(ui, `${key}.w`, x, yy, half, '宽', spec.widthCM, SHEET_SIZE.min, SHEET_SIZE.max, 1, 'cm', look, (v) => {
      const next = { ...copy(spec), widthCM: v };
      if (st.ratio) next.heightCM = clampSize(Math.round(v / st.ratio));
      set(next);
    });
    scrubField(ui, `${key}.h`, x + half + 8, yy, half, '高', spec.heightCM, SHEET_SIZE.min, SHEET_SIZE.max, 1, 'cm', look, (v) => {
      const next = { ...copy(spec), heightCM: v };
      if (st.ratio) next.widthCM = clampSize(Math.round(v * st.ratio));
      set(next);
    });
    yy += 44 + 8;
    yy += flowChips(
      ui,
      `${key}.turn`,
      x,
      yy,
      w,
      [
        {
          label: '横竖互换',
          icon: 'swap',
          selected: false,
          onClick: () => {
            set({ ...copy(spec), widthCM: spec.heightCM, heightCM: spec.widthCM });
            if (st.ratio) st.ratio = 1 / st.ratio;
          },
        },
        { label: '锁定比例', icon: st.ratio ? 'lock' : 'unlock', selected: !!st.ratio, onClick: () => (st.ratio = st.ratio ? null : spec.widthCM / spec.heightCM) },
      ],
      look,
    );
    return yy - sy;
  });

  // 格子
  const layout = guideLayout(spec.guide, spec.widthCM, spec.heightCM);
  let summary = '';
  if (spec.guide.style !== 'none') {
    if (!layout) summary = '格子太小了';
    else {
      const size = spec.guide.fit === 'square' ? `${cm(layout.cellWCM)} 厘米见方` : `${cm(layout.cellWCM)} × ${cm(layout.cellHCM)} cm`;
      summary = `${layout.cols} × ${layout.rows} 格 · ${size}`;
    }
  }
  cy += section(ui, `${key}.s.guide`, '格子', summary, x, cy, w, st, look, (sy) => {
    const g = spec.guide;
    const setGuide = (next: Partial<typeof g>) => set({ ...copy(spec), guide: { ...g, ...next } });
    let yy = sy;
    yy += flowChips(
      ui,
      `${key}.styles`,
      x,
      yy,
      w,
      GUIDE_STYLES.map((s) => ({ label: s.name, guide: s.id, selected: g.style === s.id, onClick: () => setGuide({ style: s.id }) })),
      look,
    );
    if (g.style === 'none') return yy - sy;
    yy += 10;
    const segW = Math.min(220, w);
    segmented(
      ui,
      `${key}.fit`,
      x,
      yy,
      segW,
      GUIDE_FITS.map((f) => f.name),
      GUIDE_FITS.findIndex((f) => f.id === (g.fit ?? 'stretch')),
      look,
      (i) => setGuide({ fit: GUIDE_FITS[i].id }),
    );
    if (g.fit === 'square') iconChip(ui, `${key}.autorows`, x + segW + 8, yy, '行数随纸张', !!g.autoRows, look, () => setGuide({ autoRows: !g.autoRows }));
    yy += 34 + 12;
    yy += gridPicker(ui, `${key}.grid`, x, yy, Math.min(300, w), layout?.cols ?? g.cols, layout?.rows ?? g.rows, st, look, (c, r) => setGuide({ cols: c, rows: r, autoRows: false }));
    yy += 12;
    const half = (w - 8) / 2;
    scrubField(ui, `${key}.cols`, x, yy, half, '列', g.cols, GUIDE_COUNT.min, GUIDE_COUNT.max, 1, '', look, (v) => setGuide({ cols: v }));
    scrubField(ui, `${key}.rows`, x + half + 8, yy, half, '行', layout?.rows ?? g.rows, GUIDE_COUNT.min, GUIDE_COUNT.max, 1, '', look, (v) => setGuide({ rows: v, autoRows: false }));
    yy += 52;
    scrubField(ui, `${key}.margin`, x, yy, half, '留白', Math.round(g.margin * 100), GUIDE_MARGIN.min * 100, GUIDE_MARGIN.max * 100, 1, '%', look, (v) => setGuide({ margin: v / 100 }));
    scrubField(ui, `${key}.gap`, x + half + 8, yy, half, '格间距', g.gap ?? 0, GUIDE_GAP.min, GUIDE_GAP.max, 0.5, 'cm', look, (v) => setGuide({ gap: v }));
    yy += 44 + 10;
    yy += ui.paragraph(`${key}.hint`, '数字可以直接输入，也可以按住左右拖。在小网格上按住划过，选出几列几行。', SANS(12.5), x, yy, w, alpha(panelInk(look), 0.55), 1.4);
    return yy - sy;
  });
  return cy - y;
}

/** A group of settings under a heading that folds it away. Returns its height. */
function section(ui: UI, key: string, title: string, summary: string, x: number, y: number, w: number, st: EditorState, look: Look, body: (y: number) => number) {
  const ink = panelInk(look);
  const open = !st.folded[key];
  const headH = 50;
  ui.text(`${key}.t`, title, SERIF(15, 700), x, y + 16, ink);
  const tw = ui.sprites.measure(title, SERIF(15, 700)).width;
  ui.icon(`${key}.chev`, open ? 'chevronDown' : 'chevronRight', 14, x + w - 7, y + headH / 2, alpha(ink, 0.35));
  if (summary) ui.text(`${key}.sum`, summary, SANS(12.5), x + w - 22, y + 18, alpha(ink, 0.55), { align: 'right', maxWidth: w - tw - 40 });
  ui.region({ id: `${key}.head`, x, y, w, h: headH, cursor: 'pointer', onClick: () => (st.folded[key] = open) });
  let h = headH;
  if (open) h += body(y + headH) + 16;
  ui.rect(`${key}.rule`, { x, y: y + h - 1, w, h: 1 }, 0, { fill: alpha(ink, 0.1) });
  return h;
}

// MARK: 常用

function presetGrid(ui: UI, key: string, x: number, y: number, w: number, o: SheetEditorOpts, st: EditorState, look: Look) {
  const gap = 8, cardH = 124;
  const cols = Math.max(2, Math.floor((w + gap) / (96 + gap)));
  const cardW = Math.min(120, (w - gap * (cols - 1)) / cols);
  const own = userPresets();
  const items: (SheetPreset | null)[] = [...BUILT_IN_PRESETS, ...own, null];
  const ink = panelInk(look);
  items.forEach((p, i) => {
    const cx = x + (i % cols) * (cardW + gap), cy = y + Math.floor(i / cols) * (cardH + gap);
    const card = { x: cx, y: cy, w: cardW, h: cardH };
    if (!p) {
      // 存为常用
      const kk = `${key}.preset.add`;
      const hov = ui.spring(`${kk}.hl`, ui.hover === kk ? 1 : 0, { stiffness: 600, damping: 40 });
      ui.rect(`${kk}.bg`, card, 12, { fill: alpha(ACCENT, 0.04 + 0.05 * hov), stroke: alpha(ACCENT, 0.45), strokeWidth: 1.5 });
      ui.icon(`${kk}.ic`, 'plus', 18, cx + cardW / 2, cy + cardH / 2 - 12, ACCENT);
      ui.text(`${kk}.tx`, '存为常用', SANS(13, 500), cx + cardW / 2, cy + cardH / 2 + 4, ACCENT, { align: 'center' });
      ui.region({ id: kk, ...card, cursor: 'pointer', onClick: () => (st.naming = '') });
      return;
    }
    const kk = `${key}.preset.${p.id}`;
    const selected = sameSheet(p.spec, o.spec);
    const hov = ui.spring(`${kk}.hl`, ui.hover === kk ? 1 : 0, { stiffness: 600, damping: 40 });
    ui.rect(`${kk}.bg`, card, 12, { fill: look.night ? [1, 1, 1, 0.07 + 0.04 * hov] : [0, 0, 0, 0.05 + 0.03 * hov], stroke: selected ? ACCENT : undefined, strokeWidth: selected ? 2 : 0 });
    // Its picture, fitted into the top of the card.
    const box = { x: cx + 8, y: cy + 8, w: cardW - 16, h: 68 };
    const fit = Math.min(box.w / p.spec.widthCM, box.h / p.spec.heightCM);
    const pr = { x: box.x + (box.w - p.spec.widthCM * fit) / 2, y: box.y + (box.h - p.spec.heightCM * fit) / 2, w: p.spec.widthCM * fit, h: p.spec.heightCM * fit };
    const tint = findPaper(p.spec.paperID).tint;
    ui.rect(`${kk}.paper`, pr, 0, { fill: [tint.r, tint.g, tint.b, 1], shadow: { dx: 0, dy: 1, blur: 2, color: [0, 0, 0, 0.15] } });
    const bm = thumbnailPictures.ready(p.spec, 240);
    if (bm) ui.spriteIn(`${kk}.pic`, ui.sprites.image(`sheet-thumb|${sheetSig(p.spec)}`, bm), pr);
    else if (!ui.measuring) void thumbnailPictures.picture(p.spec, 240).then(() => ui.onInvalidate());
    ui.text(`${kk}.name`, p.name, SANS(13, 600), cx + 8, cy + 80, ink, { maxWidth: cardW - 16 });
    ui.text(`${kk}.size`, `${cm(p.spec.widthCM)}×${cm(p.spec.heightCM)} cm`, SANS(11.5), cx + 8, cy + 99, alpha(ink, 0.55), { maxWidth: cardW - 16 });
    const mine = own.includes(p);
    const openMenu = () => (st.menu = { id: p.id, name: p.name, anchor: card });
    ui.region({ id: kk, ...card, cursor: 'pointer', onClick: () => o.onChange(copy(p.spec)), onContext: mine ? openMenu : undefined });
    if (mine) {
      // Its own ones can be renamed and deleted, from a little button in the corner.
      const mk = `${kk}.more`;
      const mx = cx + cardW - 24, my = cy + 4;
      const mh = ui.spring(`${mk}.hl`, ui.hover === mk ? 1 : 0, { stiffness: 600, damping: 40 });
      ui.rect(`${mk}.bg`, { x: mx, y: my, w: 20, h: 20 }, 10, { fill: look.night ? [0.2, 0.2, 0.21, 0.85 + 0.1 * mh] : [1, 1, 1, 0.85 + 0.1 * mh] });
      ui.icon(`${mk}.ic`, 'more', 14, mx + 10, my + 10, alpha(ink, 0.8));
      ui.region({ id: mk, x: mx - 4, y: my - 4, w: 28, h: 28, cursor: 'pointer', onClick: openMenu });
    }
  });
  return Math.ceil(items.length / cols) * (cardH + gap) - gap;
}

function presetDialogs(ui: UI, key: string, o: SheetEditorOpts, st: EditorState, look: Look) {
  const spec = o.spec;
  const paper = findPaper(spec.paperID);
  const style = GUIDE_STYLES.find((g) => g.id === spec.guide.style);
  const fallback = `${spec.guide.style === 'none' ? paper.name : style?.name ?? ''} ${cm(spec.widthCM)}×${cm(spec.heightCM)}`;
  const nameField = (k: string, value: string, placeholder: string, onChange: (v: string) => void, onSubmit: () => void) => (x: number, y: number, w: number) =>
    textField(ui, k, { x, y, w, value, placeholder, style: SANS(15), color: panelInk(look), boxed: true, look, autofocus: true, onChange, onSubmit });

  const save = () => {
    const name = (st.naming ?? '').trim();
    savePreset(name || fallback, spec);
    st.naming = null;
  };
  dialog(ui, `${key}.naming`, {
    open: st.naming !== null,
    title: '存为常用',
    message: '纸质、尺寸和格子一起存下来，下次一点就铺好。',
    look,
    width: 360,
    onClose: () => (st.naming = null),
    content: st.naming !== null ? nameField(`${key}.naming.f`, st.naming, fallback, (v) => (st.naming = v), save) : undefined,
    buttons: [
      { label: '取消', role: 'cancel', onClick: () => (st.naming = null) },
      { label: '保存', role: 'primary', onClick: save },
    ],
  });
  if (st.naming === null) ui.forget(`${key}.naming.f`);

  const rename = () => {
    const r = st.renaming;
    if (r && r.name.trim()) renamePreset(r.id, r.name.trim());
    st.renaming = null;
  };
  const renaming = st.renaming;
  dialog(ui, `${key}.renaming`, {
    open: !!renaming,
    title: '重命名',
    look,
    width: 340,
    onClose: () => (st.renaming = null),
    content: renaming ? nameField(`${key}.renaming.f`, renaming.name, '名称', (v) => (renaming.name = v), rename) : undefined,
    buttons: [
      { label: '取消', role: 'cancel', onClick: () => (st.renaming = null) },
      { label: '好', role: 'primary', onClick: rename },
    ],
  });
  if (!renaming) ui.forget(`${key}.renaming.f`);

  const m = st.menu;
  popover(ui, `${key}.menu`, {
    open: !!m,
    anchor: m?.anchor ?? { x: 0, y: 0, w: 0, h: 0 },
    width: 200,
    padding: 6,
    look,
    onClose: () => (st.menu = null),
    content: (x, y, w) => {
      if (!m) return 0;
      let cy = y;
      cy += menuItem(ui, `${key}.menu.rename`, x, cy, w, '重命名', look, () => {
        st.menu = null;
        st.renaming = { id: m.id, name: m.name };
      }, { icon: 'rename' });
      cy += menuItem(ui, `${key}.menu.delete`, x, cy, w, '删除', look, () => {
        st.menu = null;
        deletePreset(m.id);
      }, { icon: 'trash', destructive: true });
      return cy - y;
    },
  });
}

// MARK: Parts

interface ChipItem {
  label: string;
  selected: boolean;
  onClick: () => void;
  icon?: string;
  guide?: GuideStyle;
}

/** Chips with an optional icon or picture of a guide, wrapping onto as many lines as they need. */
function flowChips(ui: UI, key: string, x: number, y: number, w: number, items: ChipItem[], look: Look) {
  let cx = x, cy = y;
  items.forEach((it, i) => {
    const cw = iconChip(ui, `${key}.${i}`, 0, 0, it.label, it.selected, look, it.onClick, { icon: it.icon, guide: it.guide, dry: true });
    if (cx > x && cx + cw > x + w) {
      cx = x;
      cy += 40;
    }
    iconChip(ui, `${key}.${i}`, cx, cy, it.label, it.selected, look, it.onClick, { icon: it.icon, guide: it.guide });
    cx += cw + 6;
  });
  return cy - y + 34;
}

/** A capsule that can be chosen, with an icon before its word. Returns its width; height 34. */
function iconChip(ui: UI, key: string, x: number, y: number, label: string, selected: boolean, look: Look, onClick: () => void, opts: { icon?: string; guide?: GuideStyle; dry?: boolean } = {}) {
  const style = SANS(14, selected ? 600 : 400);
  const lead = opts.icon || opts.guide ? 22 : 0;
  const w = ui.sprites.measure(label, style).width + 22 + lead;
  if (opts.dry) return w;
  const hov = ui.spring(`${key}.hl`, ui.hover === key ? 1 : 0, { stiffness: 600, damping: 40 });
  const fill: C = selected ? (look.night ? [0.95, 0.95, 0.95, 0.9] : [0.11, 0.11, 0.12, 0.88]) : look.night ? [1, 1, 1, 0.1 + 0.06 * hov] : [0, 0, 0, 0.06 + 0.04 * hov];
  const ink: C = selected ? (look.night ? [0.11, 0.11, 0.12, 1] : [1, 1, 1, 1]) : panelInk(look);
  ui.rect(`${key}.bg`, { x, y, w, h: 34 }, 9, { fill });
  if (opts.icon) ui.icon(`${key}.ic`, opts.icon, 15, x + 11 + 8, y + 17, ink);
  else if (opts.guide) {
    const sp = guideIcon(ui, opts.guide);
    ui.sprite(`${key}.gi`, sp, x + 11, y + 8, { tint: [ink[0], ink[1], ink[2], 1] });
  }
  ui.text(`${key}.tx`, label, style, x + 11 + lead, y + 7, ink);
  ui.region({ id: key, x, y, w, h: 34, cursor: 'pointer', onClick });
  return w;
}

/** Two or more choices side by side, one of them on. Height 34. */
function segmented(ui: UI, key: string, x: number, y: number, w: number, labels: string[], index: number, look: Look, onPick: (i: number) => void) {
  const ink = panelInk(look);
  ui.rect(`${key}.bg`, { x, y, w, h: 34 }, 9, { fill: look.night ? [1, 1, 1, 0.1] : [0, 0, 0, 0.07] });
  const sw = (w - 4) / labels.length;
  const at = ui.spring(`${key}.at`, Math.max(0, index), { stiffness: 600, damping: 44 });
  ui.rect(`${key}.knob`, { x: x + 2 + at * sw, y: y + 2, w: sw, h: 30 }, 7, { fill: look.night ? [1, 1, 1, 0.24] : [1, 1, 1, 1], shadow: look.night ? undefined : { dx: 0, dy: 1, blur: 3, color: [0, 0, 0, 0.12] } });
  labels.forEach((l, i) => {
    ui.text(`${key}.${i}`, l, SANS(13.5, i === index ? 600 : 400), x + 2 + sw * (i + 0.5), y + 8, ink, { align: 'center' });
    ui.region({ id: `${key}.${i}`, x: x + 2 + sw * i, y, w: sw, h: 34, cursor: 'pointer', onClick: () => onPick(i) });
  });
}

/**
 * A number that can be typed, stepped, or changed by pressing on it and dragging sideways.
 * Height 44.
 */
function scrubField(ui: UI, key: string, x: number, y: number, w: number, label: string, value: number, min: number, max: number, step: number, unit: string, look: Look, onChange: (v: number) => void) {
  const ink = panelInk(look);
  const st = ui.state(`${key}.scrub`, () => ({ from: null as number | null, scrubbing: false, editing: false, text: '' }));
  const fieldKey = `${key}.field`;
  const set = (v: number) => {
    const snapped = Math.round(v / step) * step;
    const c = Math.min(max, Math.max(min, Math.round(snapped * 100) / 100));
    if (c !== value) onChange(c);
  };
  const commit = () => {
    const v = parseFloat(st.text.replace(',', '.'));
    if (Number.isFinite(v)) set(v);
    st.editing = false;
  };
  // Typing ended by pressing elsewhere.
  if (st.editing && ui.focus !== fieldKey && !ui.measuring) commit();

  const h = 44;
  ui.rect(`${key}.bg`, { x, y, w, h }, 10, { fill: look.night ? [1, 1, 1, 0.08] : [0, 0, 0, 0.05], stroke: st.scrubbing || st.editing ? ACCENT : undefined, strokeWidth: st.scrubbing || st.editing ? 1.5 : 0 });
  const lstyle = SANS(13);
  ui.text(`${key}.l`, label, lstyle, x + 10, y + 13, alpha(ink, 0.55));
  const lw = ui.sprites.measure(label, lstyle).width;
  // − and + at the end.
  const bw = 26;
  const plusX = x + w - 2 - bw, minusX = plusX - bw;
  const ux = minusX - 2;
  const uw = unit ? ui.sprites.measure(unit, SANS(12)).width : 0;
  if (unit) ui.text(`${key}.u`, unit, SANS(12), ux, y + 15, alpha(ink, 0.55), { align: 'right' });
  const valueRight = ux - (unit ? uw + 4 : 0);
  const vstyle = SANS(16);
  const valueRect = { x: x + 10 + lw + 6, y: y + 4, w: Math.max(20, valueRight - (x + 10 + lw + 6)), h: h - 8 };

  // The whole field scrubs: press and drag sideways.
  ui.region({
    id: key,
    x,
    y,
    w,
    h,
    cursor: 'ew-resize',
    onDown: () => {
      st.from = value;
      return true;
    },
    onMove: (p) => {
      if (!p.moved || st.from === null) return;
      st.scrubbing = true;
      // A step for every few points: finer for half centimetres.
      const per = step < 1 ? 9 : 6;
      set(st.from + Math.round((p.x - p.startX) / per) * step);
    },
    onUp: (p) => {
      st.from = null;
      st.scrubbing = false;
      if (p.moved) return;
      // A tap types a number in.
      st.editing = true;
      st.text = cm(value);
      ui.focusField({ id: fieldKey, value: st.text, onChange: (v) => (st.text = v), onSubmit: commit, rect: valueRect, style: vstyle });
    },
    onCancel: () => {
      st.from = null;
      st.scrubbing = false;
    },
  });
  if (st.editing && ui.focus === fieldKey) {
    textField(ui, fieldKey, { ...valueRect, value: st.text, placeholder: '', style: vstyle, color: ink, look, onChange: (v) => (st.text = v), onSubmit: commit });
  } else {
    ui.text(`${key}.v`, cm(value), vstyle, valueRight, y + 12, ink, { align: 'right' });
  }
  const btn = (k: string, bx: number, icon: string, enabled: boolean, next: number) => {
    const id = `${key}.${k}`;
    const hov = ui.spring(`${id}.hl`, ui.hover === id && enabled ? 1 : 0, { stiffness: 600, damping: 40 });
    if (hov > 0.01) ui.rect(`${id}.bg`, { x: bx, y: y + 6, w: bw, h: h - 12 }, 7, { fill: alpha(ink, 0.08 * hov) });
    ui.icon(`${id}.ic`, icon, 14, bx + bw / 2, y + h / 2, alpha(ink, enabled ? 0.85 : 0.25));
    ui.region({ id, x: bx, y, w: bw, h, cursor: enabled ? 'pointer' : 'default', onClick: () => enabled && set(next) });
  };
  btn('minus', minusX, 'minus', value > min, value - step);
  btn('plus', plusX, 'plus', value < max, value + step);
  return h;
}

/** A small grid to sweep across: where the pointer lifts is how many columns and rows. */
function gridPicker(ui: UI, key: string, x: number, y: number, w: number, cols: number, rows: number, st: EditorState, look: Look, onPick: (c: number, r: number) => void) {
  const maxCols = 12, maxRows = 8, pad = 8;
  const ink = panelInk(look);
  const cell = (w - 2 * pad) / maxCols;
  const h = cell * maxRows + 2 * pad;
  ui.rect(`${key}.bg`, { x, y, w, h }, 10, { fill: look.night ? [1, 1, 1, 0.06] : [0, 0, 0, 0.04] });
  const shown = st.grid ?? { c: cols, r: rows };
  const live = !!st.grid;
  // Drawn as one picture for each choice, so a sweep does not lay a hundred rectangles a frame.
  const sp = ui.sprites.get(`${key}.cells|${Math.round(cell * 10)}|${shown.c}|${shown.r}|${live ? 1 : 0}|${look.night ? 1 : 0}`, cell * maxCols, cell * maxRows, (ctx) => {
    for (let r = 0; r < maxRows; r++)
      for (let c = 0; c < maxCols; c++) {
        const on = c < shown.c && r < shown.r;
        const rx = c * cell + 1.5, ry = r * cell + 1.5, s = cell - 3;
        ctx.beginPath();
        ctx.roundRect(rx, ry, s, s, 3);
        if (on) {
          ctx.fillStyle = live ? 'rgb(189 51 31)' : 'rgba(189, 51, 31, 0.25)';
          ctx.fill();
        } else {
          ctx.fillStyle = look.night ? 'rgba(255,255,255,0.06)' : 'rgb(255 255 255)';
          ctx.fill();
          ctx.strokeStyle = look.night ? 'rgba(255,255,255,0.14)' : 'rgba(0,0,0,0.12)';
          ctx.lineWidth = 1;
          ctx.stroke();
        }
      }
  });
  ui.sprite(`${key}.cells`, sp, x + pad, y + pad);
  if (st.grid) {
    const label = `${st.grid.c} 列 × ${st.grid.r} 行`;
    const style = SANS(13, 600);
    const lw = ui.sprites.measure(label, style).width + 16;
    ui.rect(`${key}.tag`, { x: x + w - lw - 6, y: y + 6, w: lw, h: 24 }, 12, { fill: look.night ? [0.15, 0.15, 0.16, 0.92] : [1, 1, 1, 0.94], shadow: { dx: 0, dy: 1, blur: 4, color: [0, 0, 0, 0.15] } });
    ui.text(`${key}.tagt`, label, style, x + w - lw / 2 - 6, y + 9, ink, { align: 'center' });
  }
  const at = (px: number, py: number) => ({
    c: Math.min(maxCols, Math.max(1, Math.floor((px - x - pad) / cell) + 1)),
    r: Math.min(maxRows, Math.max(1, Math.floor((py - y - pad) / cell) + 1)),
  });
  ui.region({
    id: key,
    x,
    y,
    w,
    h,
    cursor: 'crosshair',
    onHover: (p) => {
      if (ui.pressing(key)) return;
      st.grid = p ? at(p.x, p.y) : null;
    },
    onDown: (p) => {
      st.grid = at(p.x, p.y);
      return true;
    },
    onMove: (p) => (st.grid = at(p.x, p.y)),
    onUp: (p) => {
      const g = at(p.x, p.y);
      st.grid = null;
      onPick(g.c, g.r);
    },
    onCancel: () => (st.grid = null),
  });
  return h;
}

/** A little picture of each kind of guide, white, to be tinted. */
function guideIcon(ui: UI, style: GuideStyle) {
  return ui.sprites.get(`guide-icon|${style}`, 18, 18, (ctx) => {
    const r = { x: 1.5, y: 1.5, w: 15, h: 15 };
    ctx.strokeStyle = '#fff';
    if (style === 'none') {
      ctx.setLineDash([2, 2]);
      ctx.lineWidth = 1.2;
      ctx.strokeRect(r.x, r.y, r.w, r.h);
      return;
    }
    ctx.lineWidth = 1.3;
    ctx.strokeRect(r.x, r.y, r.w, r.h);
    ctx.beginPath();
    const mx = r.x + r.w / 2, my = r.y + r.h / 2;
    if (style === 'tian' || style === 'mi') {
      ctx.moveTo(mx, r.y);
      ctx.lineTo(mx, r.y + r.h);
      ctx.moveTo(r.x, my);
      ctx.lineTo(r.x + r.w, my);
      if (style === 'mi') {
        ctx.moveTo(r.x, r.y);
        ctx.lineTo(r.x + r.w, r.y + r.h);
        ctx.moveTo(r.x + r.w, r.y);
        ctx.lineTo(r.x, r.y + r.h);
      }
    } else if (style === 'jiugong') {
      for (const k of [1 / 3, 2 / 3]) {
        ctx.moveTo(r.x + r.w * k, r.y);
        ctx.lineTo(r.x + r.w * k, r.y + r.h);
        ctx.moveTo(r.x, r.y + r.h * k);
        ctx.lineTo(r.x + r.w, r.y + r.h * k);
      }
    } else if (style === 'huigong') {
      ctx.rect(r.x + r.w * 0.19, r.y + r.h * 0.19, r.w * 0.62, r.h * 0.62);
    }
    ctx.lineWidth = 0.8;
    if (style !== 'huigong') ctx.setLineDash([1.6, 1.2]);
    ctx.stroke();
  }, 0);
}

/** A scrap of the paper, flecked with gold where the paper is. */
function swatch(ui: UI, paperID: string) {
  const p = findPaper(paperID);
  return ui.sprites.get(`paper-swatch|${paperID}`, 58, 44, (ctx) => {
    ctx.beginPath();
    ctx.roundRect(0, 0, 58, 44, 7);
    ctx.fillStyle = `rgb(${p.tint.r * 255} ${p.tint.g * 255} ${p.tint.b * 255})`;
    ctx.fill();
    if (p.flecks > 0) {
      ctx.save();
      ctx.clip();
      let seed = u64(7);
      const next = () => {
        seed = add(mul(seed, LCG_A), LCG_C);
        return toNumber(shr(seed, 33)) / 2147483647;
      };
      ctx.fillStyle = 'rgba(242, 204, 102, 0.85)';
      for (let i = 0; i < 40; i++) {
        const r = 0.5 + next() * 1.3;
        ctx.beginPath();
        ctx.ellipse(next() * 58, next() * 44, r, r * 0.7, 0, 0, Math.PI * 2);
        ctx.fill();
      }
      ctx.restore();
    }
  });
}
