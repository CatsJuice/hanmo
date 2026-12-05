// Port of apps/ios/Hanmo/Desk/Panels.swift: what the glass panels on the desk hold. Each panel is
// a function that lays itself out from a top left corner and a width and returns its height.
import {
  BRUSHES,
  cssColor,
  DESK_MATERIALS,
  findDesk,
  GUIDE_STYLES,
  hexToRGB,
  INK_COLORS,
  PAPER_SIZES,
  PAPERS,
  rgbToHex,
  type BrushKind,
  type Copybook,
  type GuideConfig,
} from '@hanmo/core';
import type { Rect } from '../gfx/compositor';
import type { UI } from '../gfx/ui';
import { alpha, button, chipRows, note, panelInk, rowChoice, sectionTitle, SERIF, slider, stepper, toggle, type Look } from '../gfx/widgets';
import { setDeskMaterial, type Desk } from '../prefs';
import type { DeskSession } from '../session';
import { drawBrushHead } from './brushHead';
import { drawRubber } from './rubber';

export type Content = (x: number, y: number, w: number) => number;

export function brushSprite(ui: UI, kind: BrushKind, w: number, h: number, opts: { ink?: [number, number, number]; load?: number; scale?: number; shadow?: [number, number, number, number] } = {}) {
  const ink = opts.ink?.map((v) => v.toFixed(2)).join(',') ?? '';
  const load = Math.round((opts.load ?? 0) * 50) / 50;
  const sh = opts.shadow;
  return ui.sprites.get(
    `brush|${kind.id}|${w.toFixed(1)}x${h.toFixed(1)}|${ink}|${load}|${opts.scale ?? 1}|${sh?.join(',') ?? ''}`,
    w,
    h,
    (ctx) => {
      const dpr = ui.sprites.dpr;
      const c = document.createElement('canvas');
      c.width = Math.ceil(w * dpr);
      c.height = Math.ceil(h * dpr);
      const cx = c.getContext('2d')!;
      cx.setTransform(dpr, 0, 0, dpr, 0, 0);
      drawBrushHead(cx, kind, w, h, { ink: opts.ink, load, scale: opts.scale });
      if (sh) {
        ctx.shadowOffsetX = sh[0];
        ctx.shadowOffsetY = sh[1];
        ctx.shadowBlur = sh[2] * 2;
        ctx.shadowColor = `rgb(0 0 0 / ${sh[3]})`;
      }
      ctx.drawImage(c, 0, 0, w, h);
    },
    sh ? 14 : 0,
  );
}

/** The rubber as it lies among the brushes. */
export function rubberSprite(ui: UI, w: number, h: number, opts: { scale?: number; shadow?: [number, number, number, number] } = {}) {
  const sh = opts.shadow;
  return ui.sprites.get(
    `rubber|${w.toFixed(1)}x${h.toFixed(1)}|${opts.scale ?? 1}|${sh?.join(',') ?? ''}`,
    w,
    h,
    (ctx) => {
      const dpr = ui.sprites.dpr;
      const c = document.createElement('canvas');
      c.width = Math.ceil(w * dpr);
      c.height = Math.ceil(h * dpr);
      const cx = c.getContext('2d')!;
      cx.setTransform(dpr, 0, 0, dpr, 0, 0);
      drawRubber(cx, w, h, { scale: opts.scale });
      if (sh) {
        ctx.shadowOffsetX = sh[0];
        ctx.shadowOffsetY = sh[1];
        ctx.shadowBlur = sh[2] * 2;
        ctx.shadowColor = `rgb(0 0 0 / ${sh[3]})`;
      }
      ctx.drawImage(c, 0, 0, w, h);
    },
    sh ? 14 : 0,
  );
}

export function penPanel(ui: UI, key: string, session: DeskSession, look: Look): Content {
  return (x, y, w) => {
    const s = session.get();
    let cy = y;
    cy += sectionTitle(ui, `${key}.t1`, '压感灵敏度', x, cy, look) + 8;
    cy += slider(ui, `${key}.pressure`, { x, y: cy, w, value: s.pressure, left: '沉稳', right: '灵敏', look, onChange: (v) => session.setPressure(v) }) + 10;
    cy += note(ui, `${key}.n1`, '越灵敏，越轻的力就能把笔按开；偏沉稳时要用力才会写粗。只对支持压感的手写笔生效。', x, cy, w, look) + 18;
    cy += sectionTitle(ui, `${key}.t2`, '防抖强度', x, cy, look) + 8;
    cy += slider(ui, `${key}.stab`, { x, y: cy, w, value: s.stabilizer, left: '关', right: '强', look, onChange: (v) => session.setStabilizer(v) }) + 10;
    cy += note(ui, `${key}.n2`, '越强，线条越平滑、手抖越不明显，但笔迹会略微慢于手；写小字或快速转折时宜调低。', x, cy, w, look);
    return cy - y;
  };
}

export function brushPanel(ui: UI, key: string, session: DeskSession, look: Look): Content {
  return (x, y, w) => {
    const s = session.get();
    let cy = y;
    cy += sectionTitle(ui, `${key}.t1`, '毛笔', x, cy, look) + 8;
    for (const kind of BRUSHES) {
      cy += rowChoice(ui, `${key}.b.${kind.id}`, {
        x,
        y: cy,
        w,
        title: kind.name,
        detail: kind.detail,
        selected: kind.id === s.brush.id,
        look,
        onClick: () => session.setBrush(kind),
        lead: {
          w: 104,
          draw: (r) => ui.spriteIn(`${key}.b.${kind.id}.head`, brushSprite(ui, kind, 104, 38), { x: r.x, y: r.y + r.h / 2 - 19, w: 104, h: 38 }),
        },
      });
    }
    cy += 18;
    cy += sectionTitle(ui, `${key}.t2`, `粗细　最宽约 ${(s.brush.widthCM * s.brushScale).toFixed(1)} 厘米`, x, cy, look) + 8;
    cy += slider(ui, `${key}.scale`, { x, y: cy, w, value: s.brushScale, min: 0.5, max: 1.8, left: '细', right: '粗', look, onChange: (v) => session.setBrushScale(v) }) + 14;
    cy += note(ui, `${key}.n`, '手写笔用力下压笔画变粗、放倒笔杆出侧锋；用鼠标或手指时，行笔越慢笔画越粗。行笔快、墨少时出飞白。', x, cy, w, look);
    return cy - y;
  };
}

let colorInput: HTMLInputElement | null = null;
function pickColor(initial: string, onPick: (hex: string) => void) {
  if (!colorInput) {
    colorInput = document.createElement('input');
    colorInput.type = 'color';
    colorInput.className = 'color-bridge';
    document.body.appendChild(colorInput);
  }
  const input = colorInput;
  input.value = initial;
  input.oninput = () => onPick(input.value);
  input.click();
}

export function inkPanel(ui: UI, key: string, session: DeskSession, look: Look): Content {
  return (x, y, w) => {
    const s = session.get();
    const ink = s.ink;
    const fg = panelInk(look);
    let cy = y;
    cy += sectionTitle(ui, `${key}.t1`, '墨色', x, cy, look) + 10;
    const cols = 4, cellW = w / cols, cellH = 70;
    const items = [...INK_COLORS.map((c) => ({ id: c.id, name: c.name, rgb: c.rgb as typeof c.rgb | null })), { id: 'custom', name: '自调', rgb: ink.color.id === 'custom' ? ink.color.rgb : null }];
    items.forEach((c, i) => {
      const col = i % cols, row = Math.floor(i / cols);
      const cx = x + col * cellW + cellW / 2, top = cy + row * cellH;
      const selected = c.id === ink.color.id;
      const k = `${key}.sw.${c.id}`;
      const hov = ui.spring(`${k}.hl`, ui.hover === k ? 1 : 0, { stiffness: 600, damping: 40 });
      const r = 19 + hov;
      ui.rect(`${k}.ring`, { x: cx - r - 4, y: top + 2 + 19 - r - 4, w: 2 * r + 8, h: 2 * r + 8 }, r + 4, {
        stroke: selected ? fg : alpha(fg, 0.22),
        strokeWidth: selected ? 2.5 : 1,
      });
      if (c.rgb) {
        ui.rect(`${k}.dot`, { x: cx - r, y: top + 2 + 19 - r, w: 2 * r, h: 2 * r }, r, { fill: [c.rgb.r, c.rgb.g, c.rgb.b, 1] });
      } else {
        const sp = ui.sprites.get('hue-wheel', 38, 38, (ctx) => {
          const g = ctx.createConicGradient(0, 19, 19);
          ['#e53935', '#fdd835', '#43a047', '#1e88e5', '#8e24aa', '#e53935'].forEach((col, j) => g.addColorStop(j / 5, col));
          ctx.fillStyle = g;
          ctx.beginPath();
          ctx.arc(19, 19, 19, 0, Math.PI * 2);
          ctx.fill();
        });
        ui.spriteIn(`${k}.dot`, sp, { x: cx - r, y: top + 2 + 19 - r, w: 2 * r, h: 2 * r });
      }
      ui.text(`${k}.name`, c.name, SERIF(12), cx, top + 48, fg, { align: 'center' });
      ui.region({
        id: k,
        x: cx - cellW / 2,
        y: top,
        w: cellW,
        h: cellH - 6,
        cursor: 'pointer',
        onClick: () => {
          if (c.id === 'custom') {
            pickColor(rgbToHex(ink.color.rgb), (hex) => session.setInk({ ...session.get().ink, color: { id: 'custom', name: '自调', rgb: hexToRGB(hex) } }));
          } else {
            const color = INK_COLORS.find((x) => x.id === c.id)!;
            session.setInk({ ...ink, color });
          }
        },
      });
    });
    cy += Math.ceil(items.length / cols) * cellH + 8;
    cy += sectionTitle(ui, `${key}.t2`, '浓淡', x, cy, look) + 8;
    cy += slider(ui, `${key}.conc`, { x, y: cy, w, value: ink.concentration, left: '淡', right: '浓', look, onChange: (v) => session.setInk({ ...session.get().ink, concentration: v }) }) + 18;
    cy += sectionTitle(ui, `${key}.t3`, '风干速度', x, cy, look) + 8;
    cy += slider(ui, `${key}.dry`, { x, y: cy, w, value: ink.drying, left: '慢', right: '快', look, onChange: (v) => session.setInk({ ...session.get().ink, drying: v }) }) + 8;
    cy += note(ui, `${key}.n`, '干得越慢，墨在纸上洇开的时间越长。换墨后需重新蘸墨，笔上旧墨会与新墨相混，可先在笔洗里洗笔。', x, cy, w, look);
    return cy - y;
  };
}

// MARK: Copybook

let imageInput: HTMLInputElement | null = null;
/** Asks for a picture from the visitor's files. Must be called from a press. */
export function pickImage(onPick: (file: File) => void) {
  if (!imageInput) {
    imageInput = document.createElement('input');
    imageInput.type = 'file';
    imageInput.accept = 'image/*';
    imageInput.className = 'color-bridge';
    document.body.appendChild(imageInput);
  }
  const input = imageInput;
  // The same file may be picked twice running.
  input.value = '';
  input.onchange = () => {
    const file = input.files?.[0];
    if (file) onPick(file);
  };
  input.click();
}

export interface CopybookSource {
  copybook: Copybook | null;
  /** A picture is being read. */
  busy: boolean;
  /** The last picture picked could not be read. */
  failed: boolean;
  pick(): void;
  change(c: Copybook): void;
  /** Moves it about by hand on the sheet. */
  place(): void;
  /** Back to the middle of the sheet, whole and upright. */
  fit(): void;
  remove(): void;
}

/** 字帖: a picture under the ink to write over, how strongly it shows and where it lies. */
export function copybookPanel(ui: UI, key: string, src: CopybookSource, look: Look): Content {
  return (x, y, w) => {
    const ink = panelInk(look);
    const c = src.copybook;
    let cy = y;
    cy += sectionTitle(ui, `${key}.t`, '字帖', x, cy, look) + 8;
    if (!c) {
      cy += note(ui, `${key}.n0`, '选一张图片铺在纸上，照着它写。图片可以随意移动、缩放、旋转，深浅可调。', x, cy, w, look) + 14;
      button(ui, `${key}.pick`, x, cy, src.busy ? '正在读取图片…' : '选择图片', 'primary', look, () => !src.busy && src.pick(), { w, disabled: src.busy });
      cy += 44;
      if (src.failed) {
        cy += 10;
        ui.text(`${key}.fail`, '这张图片读不出来，换一张试试。', SERIF(12), x, cy, [0.9, 0.28, 0.3, 1]);
        cy += 18;
      }
      return cy - y;
    }
    ui.rect(`${key}.row`, { x, y: cy, w, h: 44 }, 12, { fill: alpha(ink, 0.06) });
    toggle(ui, `${key}.show`, x + 14, cy, w - 28, '显示字帖', !c.hidden, look, (v) => src.change({ ...c, hidden: !v }));
    cy += 44 + 18;

    cy += sectionTitle(ui, `${key}.t1`, `深浅　${Math.round(c.opacity * 100)}%`, x, cy, look) + 8;
    cy += slider(ui, `${key}.opacity`, { x, y: cy, w, value: c.opacity, min: 0.05, max: 1, left: '淡', right: '浓', look, onChange: (v) => src.change({ ...c, opacity: v, hidden: false }) }) + 18;

    // Sizes are picked by ratio: each step along the slider grows it by the same share.
    cy += sectionTitle(ui, `${key}.t2`, `大小　纸宽的 ${Math.round(c.width * 100)}%`, x, cy, look) + 8;
    cy += slider(ui, `${key}.size`, { x, y: cy, w, value: Math.log2(c.width), min: -4, max: 2, left: '小', right: '大', look, onChange: (v) => src.change({ ...c, width: Math.pow(2, v) }) }) + 18;

    const deg = (c.rotation * 180) / Math.PI;
    cy += sectionTitle(ui, `${key}.t3`, `旋转　${Math.round(deg)}°`, x, cy, look) + 8;
    cy +=
      slider(ui, `${key}.turn`, {
        x,
        y: cy,
        w,
        value: deg,
        min: -180,
        max: 180,
        left: '左',
        right: '右',
        look,
        onChange: (v) => {
          // Upright and the quarter turns are easy to land on.
          const near = Math.round(v / 90) * 90;
          const d = Math.abs(v - near) < 3 ? near : Math.round(v);
          src.change({ ...c, rotation: (d * Math.PI) / 180 });
        },
      }) + 18;

    const half = (w - 10) / 2;
    button(ui, `${key}.place`, x, cy, '在纸上摆放', 'primary', look, src.place, { w: half });
    button(ui, `${key}.fit`, x + half + 10, cy, '放回正中', 'cancel', look, src.fit, { w: half });
    cy += 44 + 10;
    button(ui, `${key}.pick`, x, cy, src.busy ? '正在读取…' : '换一张图片', 'cancel', look, () => !src.busy && src.pick(), { w: half, disabled: src.busy });
    button(ui, `${key}.remove`, x + half + 10, cy, '移除字帖', 'destructive', look, src.remove, { w: half });
    cy += 44;
    if (src.failed) {
      cy += 10;
      ui.text(`${key}.fail`, '这张图片读不出来，换一张试试。', SERIF(12), x, cy, [0.9, 0.28, 0.3, 1]);
      cy += 18;
    }
    cy += 12;
    cy += note(ui, `${key}.n`, '字帖铺在纸面与墨迹之间。分享图片时可以选择不带字帖。', x, cy, w, look);
    return cy - y;
  };
}

/** Paper kind and guides, shared by the paper panel and the new-sheet dialog. */
export function paperOptions(ui: UI, key: string, x: number, y: number, w: number, paperID: string, guide: GuideConfig, look: Look, onPaper: (id: string) => void, onGuide: (g: GuideConfig) => void) {
  let cy = y;
  cy += sectionTitle(ui, `${key}.t1`, '纸质', x, cy, look) + 8;
  for (const p of PAPERS) {
    cy += rowChoice(ui, `${key}.p.${p.id}`, {
      x,
      y: cy,
      w,
      title: p.name,
      detail: p.detail,
      selected: p.id === paperID,
      look,
      onClick: () => onPaper(p.id),
      lead: {
        w: 34,
        draw: (r: Rect) =>
          ui.rect(`${key}.p.${p.id}.chip`, { x: r.x, y: r.y + r.h / 2 - 17, w: 34, h: 34 }, 3, {
            fill: [p.tint.r, p.tint.g, p.tint.b, 1],
            stroke: [0.5, 0.5, 0.5, 0.25],
            strokeWidth: 1,
          }),
      },
    });
  }
  cy += 18;
  cy += sectionTitle(ui, `${key}.t2`, '辅助线', x, cy, look) + 8;
  cy += chipRows(ui, `${key}.g`, x, cy, w, GUIDE_STYLES.map((g) => ({ label: g.name, selected: guide.style === g.id, onClick: () => onGuide({ ...guide, style: g.id }) })), look);
  if (guide.style !== 'none') {
    cy += 10;
    const sw = stepper(ui, `${key}.rows`, x, cy, `${guide.rows} 行`, guide.rows, 1, 20, look, (v) => onGuide({ ...guide, rows: v }));
    stepper(ui, `${key}.cols`, x + sw + 16, cy, `${guide.cols} 列`, guide.cols, 1, 20, look, (v) => onGuide({ ...guide, cols: v }));
    cy += 30;
  }
  return cy - y;
}

export function paperSizeOptions(ui: UI, key: string, x: number, y: number, w: number, widthCM: number, heightCM: number, look: Look, onChange: (w: number, h: number) => void) {
  let cy = y;
  cy += sectionTitle(ui, `${key}.t`, `尺寸　${widthCM} × ${heightCM} 厘米`, x, cy, look) + 8;
  cy += chipRows(ui, `${key}.s`, x, cy, w, PAPER_SIZES.map((s) => ({ label: s.name, selected: s.widthCM === widthCM && s.heightCM === heightCM, onClick: () => onChange(s.widthCM, s.heightCM) })), look);
  cy += 10;
  const sw = stepper(ui, `${key}.w`, x, cy, `宽 ${widthCM}`, widthCM, 20, 140, look, (v) => onChange(v, heightCM));
  stepper(ui, `${key}.h`, x + sw + 16, cy, `高 ${heightCM}`, heightCM, 20, 140, look, (v) => onChange(widthCM, v));
  cy += 30;
  return cy - y;
}

export function deskPanel(ui: UI, key: string, desk: Desk): Content {
  return (x, y, w) => {
    const look = desk.look;
    const fg = panelInk(look);
    let cy = y;
    cy += sectionTitle(ui, `${key}.t`, '桌面', x, cy, look) + 10;
    const cols = 3, gap = 10, cw = (w - gap * (cols - 1)) / cols, sh = 62, rowH = sh + 30;
    DESK_MATERIALS.forEach((m, i) => {
      const col = i % cols, row = Math.floor(i / cols);
      const sx = x + col * (cw + gap), sy = cy + row * rowH;
      const k = `${key}.m.${m.id}`;
      const selected = m.id === desk.id;
      const mat = findDesk(m.id, desk.dark);
      ui.op({ kind: 'desk', key: `${k}.surface`, rect: { x: sx, y: sy, w: cw, h: sh }, material: mat, layout: { w: cw, h: sh }, name: `swatch:${m.id}:${desk.dark}`, radius: 8 });
      ui.rect(`${k}.frame`, { x: sx - 1, y: sy - 1, w: cw + 2, h: sh + 2 }, 9, {
        stroke: selected ? fg : [0.5, 0.5, 0.5, 0.25],
        strokeWidth: selected ? 2.5 : 1,
      });
      ui.text(`${k}.name`, m.name, SERIF(12, selected ? 600 : 400), sx, sy + sh + 6, fg);
      ui.region({ id: k, x: sx, y: sy, w: cw, h: rowH - 6, cursor: 'pointer', onClick: () => setDeskMaterial(m.id) });
    });
    cy += Math.ceil(DESK_MATERIALS.length / cols) * rowH;
    return cy - y - 8;
  };
}

// MARK: Rubber

/** The rubber: a round one of a chosen size, or one that empties a guide cell at a touch. */
export function eraserPanel(ui: UI, key: string, session: DeskSession, hasGuides: boolean, look: Look): Content {
  return (x, y, w) => {
    const s = session.get();
    const mode = hasGuides ? s.eraserMode : 'free';
    let cy = y;
    cy += sectionTitle(ui, `${key}.t1`, '擦除方式', x, cy, look) + 8;
    cy +=
      chipRows(
        ui,
        `${key}.mode`,
        x,
        cy,
        w,
        [
          { label: '自由擦除', selected: mode === 'free', onClick: () => session.setEraserMode('free') },
          { label: '整格擦除', selected: mode === 'cell', onClick: () => hasGuides && session.setEraserMode('cell') },
        ],
        look,
      ) + 8;
    cy += note(
      ui,
      `${key}.n1`,
      hasGuides ? (mode === 'cell' ? '点一下或划过，整格的字迹一并擦去。' : '像橡皮一样，擦去笔尖划过的地方。') : '整格擦除需要先在纸张设置里开启格线。',
      x,
      cy,
      w,
      look,
    );
    if (mode === 'free') {
      cy += 18;
      cy += sectionTitle(ui, `${key}.t2`, '橡皮大小', x, cy, look) + 8;
      // A hint of the size beside the slider, not to scale.
      const box = 62;
      const ink = panelInk(look);
      slider(ui, `${key}.size`, { x, y: cy + (box - 28) / 2, w: w - box - 12, value: s.eraserSize, min: 0.3, max: 8, left: '小', right: '大', look, onChange: (v) => session.setEraserSize(v) });
      const d = 5 + s.eraserSize * 7;
      ui.rect(`${key}.dot`, { x: x + w - box / 2 - d / 2, y: cy + box / 2 - d / 2, w: d, h: d }, d / 2, { fill: alpha(ink, 0.08), stroke: alpha(ink, 0.55), strokeWidth: 1.5 });
      cy += box + 4;
      cy += note(ui, `${key}.n2`, `${s.eraserSize.toFixed(1)} 厘米`, x, cy, w, look);
    }
    return cy - y;
  };
}

// MARK: Sharing

const readFlag = (k: string) => localStorage.getItem(`hanmo.${k}`) === 'true';
const writeFlag = (k: string, v: boolean) => localStorage.setItem(`hanmo.${k}`, String(v));

export interface ShareSource {
  hasGuides: boolean;
  /** A copybook shows on the sheet. */
  hasCopybook: boolean;
  /** 特效: something lies on the strokes that is not part of the work (snow). */
  hasEffects?: boolean;
  /** The sheet as a PNG, at most `maxSide` on its long side. */
  picture(maxSide: number, guides: boolean, paper: boolean, copybook: boolean, effects: boolean): Promise<Blob | null>;
  /** Hands the finished file on (share sheet or download). */
  deliver(blob: Blob): Promise<void>;
}

/**
 * What goes into the shared picture, asked before the file is handed on: a preview, and two
 * choices kept between visits.
 */
export function sharePanel(ui: UI, key: string, src: ShareSource, look: Look, invalidate: () => void): Content {
  const st = ui.state(key, () => ({
    hideGuides: readFlag('shareHideGuides'),
    hidePaper: readFlag('shareHidePaper'),
    hideCopybook: readFlag('shareHideCopybook'),
    hideEffects: readFlag('shareHideEffects'),
    preview: null as { sprite: string; bitmap: ImageBitmap } | null,
    wanted: '',
    gen: 0,
    working: false,
    failed: false,
  }));
  return (x, y, w) => {
    const guides = src.hasGuides && !st.hideGuides, paper = !st.hidePaper;
    // The copybook lies on the paper, and goes with it.
    const copybook = src.hasCopybook && !st.hideCopybook && paper;
    const effects = !!src.hasEffects && !st.hideEffects;
    const want = `${guides}|${paper}|${copybook}|${effects}`;
    if (st.wanted !== want) {
      st.wanted = want;
      const gen = ++st.gen;
      void src
        .picture(760, guides, paper, copybook, effects)
        .then((b) => (b ? createImageBitmap(b) : null))
        .then((bm) => {
          if (!bm || gen !== st.gen) return;
          if (st.preview) {
            ui.sprites.drop(st.preview.sprite);
            st.preview.bitmap.close();
          }
          st.preview = { sprite: `${key}.preview.${gen}`, bitmap: bm };
          invalidate();
        });
    }
    const ink = panelInk(look);
    let cy = y;
    // The preview.
    const ph = 190;
    if (st.preview) {
      const sp = ui.sprites.image(st.preview.sprite, st.preview.bitmap);
      const k = Math.min(w / sp.w, ph / sp.h);
      const r = { x: x + (w - sp.w * k) / 2, y: cy + (ph - sp.h * k) / 2, w: sp.w * k, h: sp.h * k };
      if (st.hidePaper) {
        // The grey squares that stand for "nothing here".
        const board = ui.sprites.get(`${key}.board`, 80, 80, (ctx) => {
          ctx.fillStyle = 'rgb(247 247 247)';
          ctx.fillRect(0, 0, 80, 80);
          ctx.fillStyle = 'rgb(214 214 214)';
          for (let j = 0; j < 8; j++) for (let i = 0; i < 8; i++) if ((i + j) % 2) ctx.fillRect(i * 10, j * 10, 10, 10);
        });
        ui.pushClip(r);
        for (let by = 0; by < r.h; by += 80) for (let bx = 0; bx < r.w; bx += 80) ui.spriteIn(`${key}.board.${bx}.${by}`, board, { x: r.x + bx, y: r.y + by, w: 80, h: 80 });
        ui.popClip();
      } else {
        ui.rect(`${key}.shadow`, r, 3, { fill: [0, 0, 0, 0], shadow: { dx: 0, dy: 2, blur: 4, color: [0, 0, 0, 0.16] } });
      }
      ui.spriteIn(`${key}.img`, sp, r, { radius: st.hidePaper ? 6 : 3 });
    }
    cy += ph + 16;

    // The two choices.
    const rows = 2 + (src.hasCopybook ? 1 : 0) + (src.hasEffects ? 1 : 0);
    ui.rect(`${key}.rows`, { x, y: cy, w, h: 44 * rows }, 12, { fill: alpha(ink, 0.06) });
    toggle(ui, `${key}.guides`, x + 14, cy, w - 28, '隐藏网格线', st.hideGuides, look, (v) => {
      st.hideGuides = v;
      writeFlag('shareHideGuides', v);
    }, !src.hasGuides);
    ui.rect(`${key}.div`, { x: x + 14, y: cy + 44, w: w - 28, h: 0.5 }, 0, { fill: alpha(ink, 0.15) });
    toggle(ui, `${key}.paper`, x + 14, cy + 44, w - 28, '隐藏背景（透明 PNG）', st.hidePaper, look, (v) => {
      st.hidePaper = v;
      writeFlag('shareHidePaper', v);
    });
    if (src.hasCopybook) {
      ui.rect(`${key}.div2`, { x: x + 14, y: cy + 88, w: w - 28, h: 0.5 }, 0, { fill: alpha(ink, 0.15) });
      toggle(ui, `${key}.copybook`, x + 14, cy + 88, w - 28, '隐藏字帖', st.hideCopybook || st.hidePaper, look, (v) => {
        st.hideCopybook = v;
        writeFlag('shareHideCopybook', v);
      }, st.hidePaper);
    }
    if (src.hasEffects) {
      const ey = cy + 44 * (rows - 1);
      ui.rect(`${key}.div3`, { x: x + 14, y: ey, w: w - 28, h: 0.5 }, 0, { fill: alpha(ink, 0.15) });
      toggle(ui, `${key}.effects`, x + 14, ey, w - 28, '隐藏特效', st.hideEffects, look, (v) => {
        st.hideEffects = v;
        writeFlag('shareHideEffects', v);
      });
    }
    cy += 44 * rows + 16;

    if (st.failed) {
      ui.text(`${key}.fail`, '图片生成失败，请再试一次。', SERIF(12), x, cy, [0.9, 0.28, 0.3, 1]);
      cy += 24;
    }
    button(
      ui,
      `${key}.go`,
      x,
      cy,
      st.working ? '正在生成图片…' : '分享',
      'primary',
      look,
      () => {
        if (st.working) return;
        st.working = true;
        st.failed = false;
        invalidate();
        // Let the button show that it is working before the sheet is drawn.
        setTimeout(async () => {
          const blob = await src.picture(6000, guides, paper, copybook, effects).catch(() => null);
          st.working = false;
          if (blob) await src.deliver(blob);
          else st.failed = true;
          invalidate();
        }, 30);
      },
      { w, disabled: st.working },
    );
    cy += 44;
    return cy - y;
  };
}

void cssColor;
