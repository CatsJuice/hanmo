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
  type GuideConfig,
} from '@hanmo/core';
import type { Rect } from '../gfx/compositor';
import type { UI } from '../gfx/ui';
import { alpha, chipRows, note, panelInk, rowChoice, sectionTitle, SERIF, slider, stepper, type Look } from '../gfx/widgets';
import { setDeskMaterial, type Desk } from '../prefs';
import type { DeskSession } from '../session';
import { drawBrushHead } from './brushHead';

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

export function penPanel(ui: UI, key: string, session: DeskSession, look: Look): Content {
  return (x, y, w) => {
    const s = session.get();
    let cy = y;
    cy += sectionTitle(ui, `${key}.t1`, '压感灵敏度', x, cy, look) + 8;
    cy += slider(ui, `${key}.pressure`, { x, y: cy, w, value: s.pressure, left: '沉稳', right: '灵敏', look, onChange: (v) => session.setPressure(v) }) + 8;
    cy += note(ui, `${key}.n1`, '越灵敏，越轻的力就能把笔按开；偏沉稳时要用力才会写粗。只对支持压感的手写笔生效。', x, cy, w, look) + 18;
    cy += sectionTitle(ui, `${key}.t2`, '防抖强度', x, cy, look) + 8;
    cy += slider(ui, `${key}.stab`, { x, y: cy, w, value: s.stabilizer, left: '关', right: '强', look, onChange: (v) => session.setStabilizer(v) }) + 8;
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

void cssColor;
