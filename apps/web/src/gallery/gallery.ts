// Port of apps/ios/Hanmo/Gallery/GalleryView.swift onto the canvas: every work a sheet lying on
// the desk, which can be filed into folders (drag a work onto a folder, or select several and
// move them). The works scroll under the glass controls at the top.
import { defaultGuide, findPaper, PAPER_SIZES, type Artwork, type GuideConfig, type WorkFolder } from '@hanmo/core';
import type { Rect } from '../gfx/compositor';
import type { Sprite } from '../gfx/sprites';
import type { PEvent, UI } from '../gfx/ui';
import { alpha, BLUE, deskText, dialog, glassButton, inside, menuItem, menuWidth, pill, popover, resetTip, SERIF, textField, type Look } from '../gfx/widgets';
import { paperOptions, paperSizeOptions } from '../desk/panels';
import { currentDesk } from '../prefs';
import { store } from '../store';

function formatDate(t: number) {
  return new Date(t).toLocaleString('zh-CN', { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' });
}

/** Decodes thumbnails into bitmaps, once each. */
class Thumbs {
  private bitmaps = new Map<string, ImageBitmap | null>();
  constructor(private invalidate: () => void) {}
  get(ui: UI, url: string | undefined): Sprite | null {
    if (!url) return null;
    const b = this.bitmaps.get(url);
    if (b === undefined) {
      this.bitmaps.set(url, null);
      void fetch(url)
        .then((r) => r.blob())
        .then((blob) => createImageBitmap(blob))
        .then((bm) => {
          this.bitmaps.set(url, bm);
          this.invalidate();
        })
        .catch(() => {});
      return null;
    }
    return b ? ui.sprites.image(`thumb|${url}`, b) : null;
  }
}

type Menu = { anchor: Rect; kind: 'move' | 'work' | 'folder'; work?: Artwork; folder?: WorkFolder };

interface NewWork {
  title: string;
  paperID: string;
  size: { w: number; h: number };
  guide: GuideConfig;
}

export class GalleryScreen {
  private folderID: string | null = null;
  private creating: NewWork | null = null;
  private renaming: Artwork | null = null;
  private deleting: Artwork | null = null;
  private naming: { folder: WorkFolder | null } | null = null;
  private name = '';
  private selecting = false;
  private selection = new Set<string>();
  private confirmingDelete = false;
  private menu: Menu | null = null;
  private drag: { ids: string[]; x: number; y: number; w: number; h: number; sprite: Sprite | null; tint: [number, number, number] } | null = null;
  private dropTarget: string | null = null;
  private dropRects = new Map<string, Rect>();
  private scroll = { y: 0, v: 0, drag: null as null | { y: number; start: number } };
  private thumbs: Thumbs;
  /** Where each work's thumbnail was last drawn, for the flight to and from the desk. */
  readonly thumbRects = new Map<string, Rect>();
  /** A work not drawn in its place (it is in flight). */
  hidden: string | null = null;

  constructor(private hooks: { invalidate: () => void; open: (work: Artwork, from: Rect | null) => void }) {
    this.thumbs = new Thumbs(hooks.invalidate);
    store.subscribe(hooks.invalidate);
  }

  private get folder() {
    return store.folders.find((f) => f.id === this.folderID) ?? null;
  }

  private finish(action: () => void) {
    action();
    this.selecting = false;
    this.selection = new Set();
    this.menu = null;
  }

  escape() {
    if (this.creating || this.renaming || this.deleting || this.naming || this.confirmingDelete || this.menu) {
      this.creating = null;
      this.renaming = null;
      this.deleting = null;
      this.naming = null;
      this.confirmingDelete = false;
      this.menu = null;
      return true;
    }
    if (this.selecting) {
      this.finish(() => {});
      return true;
    }
    return false;
  }

  /** The current thumbnail of a work, as a sprite, if it has one. */
  thumbSprite(ui: UI, work: Artwork) {
    return this.thumbs.get(ui, store.thumbnails.get(work.id));
  }

  build(ui: UI) {
    const desk = currentDesk();
    const look = desk.look;
    const W = ui.width, H = ui.height;
    const folder = this.folder;
    const works = store.worksIn(folder?.id ?? null);
    const folders = folder ? [] : store.folders;
    const padX = W < 600 ? 20 : 36;
    this.dropRects.clear();
    this.thumbRects.clear();

    ui.op({ kind: 'desk', key: 'desk', rect: { x: 0, y: 0, w: W, h: H }, material: desk.material, layout: { w: W, h: H }, name: 'desk' });

    // Layout.
    const colMin = W < 600 ? 150 : 230, gapX = W < 600 ? 18 : 34, gapY = 38;
    const cols = Math.max(1, Math.floor((W - 2 * padX + gapX) / (colMin + gapX)));
    const colW = (W - 2 * padX - gapX * (cols - 1)) / cols;
    const thumbH = W < 600 ? 160 : 210;
    const cardH = thumbH + 12 + 42;
    const items = [...folders.map((f) => ({ folder: f })), ...works.map((w) => ({ work: w }))];
    const rows = Math.ceil(items.length / cols);
    const gridTop = 34 + 52 + 34;
    const contentH = gridTop + rows * (cardH + gapY) - gapY + 48;

    // Scrolling, with a little glide after a flick.
    const sc = this.scroll;
    const maxScroll = Math.max(0, contentH - H);
    if (!sc.drag && Math.abs(sc.v) > 2) {
      sc.y += sc.v * ui.dt;
      sc.v *= Math.pow(0.05, ui.dt);
      ui.wantsFrame = true;
    }
    sc.y = Math.min(maxScroll, Math.max(0, sc.y));
    const oy = -sc.y;
    ui.region({
      id: 'grid.scroll',
      x: 0,
      y: 0,
      w: W,
      h: H,
      onWheel: (e) => {
        sc.y = Math.min(maxScroll, Math.max(0, sc.y + e.deltaY));
        sc.v = 0;
        this.menu = null;
        return true;
      },
      onDown: (p) => {
        if (p.e.pointerType === 'mouse') return true;
        sc.drag = { y: p.e.clientY, start: sc.y };
        sc.v = 0;
      },
      onMove: (p) => {
        if (!sc.drag) return;
        const ny = Math.min(maxScroll, Math.max(0, sc.drag.start - (p.y - sc.drag.y)));
        sc.v = (ny - sc.y) / Math.max(ui.dt, 1 / 120);
        sc.y = ny;
      },
      onUp: () => (sc.drag = null),
      onCancel: () => (sc.drag = null),
    });

    // Title, scrolling with the works.
    const titleX = folder ? padX + 56 : padX;
    const titleStyle = SERIF(folder ? 34 : 40, 700);
    const tw = deskText(ui, 'title', folder ? folder.name : '翰墨', titleStyle, titleX, 30 + oy + (folder ? 4 : 0), look, { maxWidth: W * 0.45 });
    const count = this.selecting ? `已选 ${this.selection.size} 件` : `${works.length} 件作品`;
    deskText(ui, 'count', count, SERIF(14), titleX + tw + 14, 52 + oy, look, { opacity: 0.55 });

    if (!items.length) {
      const cx = W / 2, cy = H / 2;
      deskText(ui, 'empty.h', folder ? '文件夹是空的' : '案上无纸', SERIF(26, 700), cx, cy - 30, look, { align: 'center', opacity: 0.85 });
      deskText(ui, 'empty.p', folder ? '把作品拖到文件夹上，或在这里铺一张新纸。' : '点右上角「铺纸」，开始第一幅字。', SERIF(15), cx, cy + 10, look, { align: 'center', opacity: 0.55 });
    }

    ui.pushClip({ x: 0, y: 0, w: W, h: H });
    items.forEach((it, i) => {
      const col = i % cols, row = Math.floor(i / cols);
      const x = padX + col * (colW + gapX), y = gridTop + row * (cardH + gapY) + oy;
      if (y > H + 20 || y + cardH < -20) return;
      if ('folder' in it && it.folder) this.folderCard(ui, it.folder, x, y, colW, thumbH, look);
      else if ('work' in it && it.work) this.workCard(ui, it.work, x, y, colW, thumbH, look);
    });
    ui.popClip();

    this.header(ui, look, padX, works.length);
    this.overlays(ui, look);

    // What is being dragged follows the pointer.
    if (this.drag) {
      const d = this.drag;
      const k = 0.55;
      const r = { x: d.x - (d.w * k) / 2, y: d.y - (d.h * k) / 2, w: d.w * k, h: d.h * k };
      if (d.sprite) {
        ui.rect('drag.shadow', r, 4, { fill: [0, 0, 0, 0], shadow: { dx: 0, dy: 10, blur: 14, color: [0, 0, 0, 0.35] } });
        ui.spriteIn('drag.img', d.sprite, r, { radius: 4 });
      } else {
        ui.rect('drag.img', r, 4, { fill: [...d.tint, 1], shadow: { dx: 0, dy: 10, blur: 14, color: [0, 0, 0, 0.35] } });
      }
      if (d.ids.length > 1) {
        ui.rect('drag.badge', { x: r.x + r.w - 14, y: r.y - 10, w: 24, h: 24 }, 12, { fill: BLUE });
        ui.text('drag.count', String(d.ids.length), SERIF(13, 700), r.x + r.w - 2, r.y - 6, [1, 1, 1, 1], { align: 'center' });
      }
    }
  }

  private header(ui: UI, look: Look, padX: number, workCount: number) {
    const W = ui.width;
    const y = 34;
    const folder = this.folder;
    if (folder) {
      const dropping = this.dropTarget === 'back';
      const s = ui.spring('back.drop', dropping ? 1.25 : 1);
      const size = 44 * s;
      resetTip(ui, 'g.back');
      glassButton(ui, 'g.back', {
        x: padX + 22 - size / 2,
        y: y + 22 - size / 2,
        size,
        icon: 'back',
        look,
        label: '返回作品集',
        onClick: () => this.finish(() => (this.folderID = null)),
      });
      this.dropRects.set('back', { x: padX, y, w: 44, h: 44 });
    }
    // Pills from the right.
    type P = { key: string; icon: string; label: string; disabled?: boolean; onClick: (p: PEvent, r: Rect) => void };
    const pills: P[] = this.selecting
      ? [
          { key: 'p.move', icon: 'folder', label: '移动', disabled: !this.selection.size, onClick: (_p, r) => (this.menu = { anchor: r, kind: 'move' }) },
          { key: 'p.delete', icon: 'trash', label: '删除', disabled: !this.selection.size, onClick: () => (this.confirmingDelete = true) },
          { key: 'p.done', icon: 'check', label: '完成', onClick: () => this.finish(() => {}) },
        ]
      : [
          ...(workCount > 0 ? [{ key: 'p.select', icon: 'select', label: '选择', onClick: () => (this.selecting = true) }] : []),
          ...(!folder
            ? [
                {
                  key: 'p.folder',
                  icon: 'folderPlus',
                  label: '文件夹',
                  onClick: () => {
                    this.name = '';
                    this.naming = { folder: null };
                  },
                },
              ]
            : []),
          {
            key: 'p.new',
            icon: 'plus',
            label: '铺纸',
            onClick: () => (this.creating = { title: '', paperID: 'sheng', size: { w: PAPER_SIZES[1].widthCM, h: PAPER_SIZES[1].heightCM }, guide: { ...defaultGuide(), style: 'mi' } }),
          },
        ];
    let x = W - padX;
    for (let i = pills.length - 1; i >= 0; i--) {
      const p = pills[i];
      const w = pill(ui, p.key, { x: 0, y, icon: p.icon, label: p.label, look, dry: true });
      x -= w;
      const rect = { x, y, w, h: 44 };
      pill(ui, p.key, { x, y, icon: p.icon, label: p.label, look, disabled: p.disabled, onClick: (e) => p.onClick(e, rect) });
      x -= 10;
    }
  }

  private thumb(ui: UI, key: string, work: Artwork, box: Rect, opts: { lift?: number; radius?: number } = {}) {
    const aspect = work.widthCM / work.heightCM;
    let w = box.w, h = w / aspect;
    if (h > box.h) {
      h = box.h;
      w = h * aspect;
    }
    const r = { x: box.x + (box.w - w) / 2, y: box.y + (box.h - h) / 2, w, h };
    const lift = opts.lift ?? 0;
    const radius = opts.radius ?? 6;
    ui.rect(`${key}.shadow`, r, radius, { fill: [0, 0, 0, 0], shadow: { dx: 0, dy: 2 + 4 * lift, blur: 3 + 6 * lift, color: [0, 0, 0, 0.2 + 0.08 * lift] } });
    const sp = this.thumbSprite(ui, work);
    if (sp) ui.spriteIn(`${key}.img`, sp, r, { radius });
    else {
      const t = findPaper(work.paperID).tint;
      ui.rect(`${key}.img`, r, radius, { fill: [t.r, t.g, t.b, 1] });
    }
    return r;
  }

  private workCard(ui: UI, w: Artwork, x: number, y: number, colW: number, thumbH: number, look: Look) {
    const key = `card.${w.id}`;
    const selected = this.selection.has(w.id);
    const hov = ui.spring(`${key}.lift`, ui.hover === key && !this.drag ? 1 : 0, { stiffness: 400, damping: 30 });
    const box = { x, y, w: colW, h: thumbH };
    let img: Rect;
    if (this.hidden === w.id || this.drag?.ids.includes(w.id)) {
      const aspect = w.widthCM / w.heightCM;
      let tw = colW, th = tw / aspect;
      if (th > thumbH) {
        th = thumbH;
        tw = th * aspect;
      }
      img = { x: x + (colW - tw) / 2, y: y + (thumbH - th) / 2, w: tw, h: th };
      if (this.drag?.ids.includes(w.id)) ui.rect(`${key}.ghost`, img, 6, { stroke: alpha(look.deskInk, 0.3), strokeWidth: 1.5 });
    } else {
      img = this.thumb(ui, key, w, box, { lift: hov });
    }
    this.thumbRects.set(w.id, img);
    if (this.selecting) {
      const mx = img.x + img.w - 34, my = img.y + img.h - 34;
      ui.rect(`${key}.mark`, { x: mx, y: my, w: 26, h: 26 }, 13, { fill: selected ? BLUE : [0, 0, 0, 0.25], stroke: [1, 1, 1, 1], strokeWidth: 2, shadow: { dx: 0, dy: 1, blur: 2, color: [0, 0, 0, 0.3] } });
      if (selected) ui.icon(`${key}.check`, 'check', 16, mx + 13, my + 13, [1, 1, 1, 1], 2.6);
    }
    const cy = y + thumbH + 12;
    deskText(ui, `${key}.t`, w.title, SERIF(16, 700), x + colW / 2, cy, look, { align: 'center', maxWidth: colW - 40 });
    deskText(ui, `${key}.d`, `${findPaper(w.paperID).name} · ${w.widthCM}×${w.heightCM} · ${formatDate(w.updatedAt)}`, SERIF(12), x + colW / 2, cy + 25, look, {
      align: 'center',
      opacity: 0.5,
      maxWidth: colW,
    });
    const card = { x, y, w: colW, h: thumbH + 54 };
    ui.region({
      id: key,
      ...card,
      cursor: 'pointer',
      handOff: 'grid.scroll',
      onClick: () => {
        if (this.selecting) {
          const next = new Set(this.selection);
          if (selected) next.delete(w.id);
          else next.add(w.id);
          this.selection = next;
        } else {
          this.hooks.open(w, img);
        }
      },
      onContext: (p) => (this.menu = { anchor: { x: p.x, y: p.y, w: 1, h: 1 }, kind: 'work', work: w }),
      onDragStart: (p) => {
        const ids = this.selecting && this.selection.has(w.id) ? [...this.selection] : [w.id];
        if (this.selecting && !this.selection.has(w.id)) return false;
        const t = findPaper(w.paperID).tint;
        this.drag = { ids, x: p.x, y: p.y, w: img.w, h: img.h, sprite: this.thumbSprite(ui, w), tint: [t.r, t.g, t.b] };
        this.menu = null;
        return true;
      },
      onMove: (p) => {
        if (!this.drag) return;
        this.drag.x = p.x;
        this.drag.y = p.y;
        this.dropTarget = null;
        for (const [id, r] of this.dropRects) if (inside(r, p.x, p.y)) this.dropTarget = id;
      },
      onUp: () => this.endDrag(),
      onCancel: () => {
        this.drag = null;
        this.dropTarget = null;
      },
    });
    // The menu button, shown under the pointer (always on touch screens).
    if (!this.selecting) {
      const touch = matchMedia('(hover: none)').matches;
      const mk = `${key}.more`;
      const show = ui.spring(`${mk}.o`, touch ? 0.6 : ui.hover === key || ui.hover === mk ? 0.75 : 0, { stiffness: 500, damping: 40 });
      const mr = { x: x + colW - 34, y: cy + 14, w: 30, h: 26 };
      if (show > 0.01) ui.icon(`${mk}.ic`, 'more', 20, mr.x + 15, mr.y + 13, alpha(look.deskInk, show));
      ui.region({ id: mk, ...mr, cursor: 'pointer', onClick: () => (this.menu = { anchor: mr, kind: 'work', work: w }) });
    }
  }

  private endDrag() {
    const d = this.drag;
    this.drag = null;
    const target = this.dropTarget;
    this.dropTarget = null;
    if (!d || !target) return;
    store.move(new Set(d.ids), target === 'back' ? null : target);
    if (this.selecting) this.finish(() => {});
  }

  private folderArt(ui: UI, part: 'back' | 'front') {
    return ui.sprites.get(
      `folder-${part}`,
      220,
      part === 'back' ? 160 : 120,
      (ctx) => {
        if (part === 'back') {
          const g = ctx.createLinearGradient(0, 0, 0, 160);
          g.addColorStop(0, '#c8a46a');
          g.addColorStop(1, '#a8834c');
          ctx.fillStyle = g;
          ctx.beginPath();
          const r = 12;
          ctx.moveTo(r, 19);
          ctx.lineTo(75, 19);
          ctx.lineTo(88, 0);
          ctx.lineTo(220 - r, 0);
          ctx.arcTo(220, 0, 220, r, r);
          ctx.lineTo(220, 160 - r);
          ctx.arcTo(220, 160, 220 - r, 160, r);
          ctx.lineTo(r, 160);
          ctx.arcTo(0, 160, 0, 160 - r, r);
          ctx.lineTo(0, 19 + r);
          ctx.arcTo(0, 19, r, 19, r);
          ctx.fill();
        } else {
          ctx.shadowColor = 'rgb(0 0 0 / 0.25)';
          ctx.shadowBlur = 14;
          ctx.shadowOffsetY = 6;
          const g = ctx.createLinearGradient(0, 0, 0, 120);
          g.addColorStop(0, 'rgb(226 196 140 / 0.96)');
          g.addColorStop(1, 'rgb(196 160 104 / 0.98)');
          ctx.fillStyle = g;
          ctx.beginPath();
          ctx.roundRect(0, 0, 220, 120, 12);
          ctx.fill();
          ctx.shadowColor = 'transparent';
          ctx.fillStyle = 'rgb(255 255 255 / 0.4)';
          ctx.fillRect(10, 0, 200, 1);
        }
      },
      part === 'front' ? 22 : 0,
    );
  }

  private folderCard(ui: UI, f: WorkFolder, x: number, y: number, colW: number, thumbH: number, look: Look) {
    const key = `folder.${f.id}`;
    const inside_ = store.worksIn(f.id);
    const drop = ui.spring(`${key}.drop`, this.dropTarget === f.id ? 1 : 0);
    const cx = x + colW / 2;
    const fw = Math.min(220, colW - 10);
    const k = fw / 220;
    const bottom = y + thumbH;
    ui.spriteIn(`${key}.back`, this.folderArt(ui, 'back'), { x: cx - fw / 2, y: bottom - 18 - 160 * k, w: fw, h: 160 * k });
    inside_.slice(0, 3).forEach((w, i) => {
      const aspect = w.widthCM / w.heightCM;
      let tw = 120 * k, th = tw / aspect;
      if (th > 130 * k) {
        th = 130 * k;
        tw = th * aspect;
      }
      const sx = cx + (i - 1) * 18 * k - tw / 2, sy = bottom - 40 * k - th - i * 4 * k;
      const rot = ((i - 1) * 6 * Math.PI) / 180;
      const sp = this.thumbSprite(ui, w);
      ui.rect(`${key}.s${i}.sh`, { x: sx, y: sy, w: tw, h: th }, 3, { fill: [0, 0, 0, 0], shadow: { dx: 0, dy: 1, blur: 3, color: [0, 0, 0, 0.2] }, rotate: rot });
      if (sp) ui.spriteIn(`${key}.s${i}`, sp, { x: sx, y: sy, w: tw, h: th }, { rotate: rot, radius: 3 });
      else {
        const t = findPaper(w.paperID).tint;
        ui.rect(`${key}.s${i}`, { x: sx, y: sy, w: tw, h: th }, 3, { fill: [t.r, t.g, t.b, 1], rotate: rot });
      }
    });
    const s = 1 + 0.05 * drop;
    const front = { x: cx - (fw * s) / 2, y: bottom - 10 - 120 * k * s, w: fw * s, h: 120 * k * s };
    ui.spriteIn(`${key}.front`, this.folderArt(ui, 'front'), front, { tint: [1 + 0.12 * drop, 1 + 0.12 * drop, 1 + 0.12 * drop, 1] });
    const cy = y + thumbH + 12;
    deskText(ui, `${key}.t`, f.name, SERIF(16, 700), cx, cy, look, { align: 'center', maxWidth: colW - 40 });
    deskText(ui, `${key}.d`, `${inside_.length} 件作品`, SERIF(12), cx, cy + 25, look, { align: 'center', opacity: 0.5 });
    const card = { x, y, w: colW, h: thumbH + 54 };
    this.dropRects.set(f.id, card);
    ui.region({
      id: key,
      ...card,
      cursor: 'pointer',
      handOff: 'grid.scroll',
      onClick: () => {
        if (!this.selecting) {
          this.folderID = f.id;
          this.scroll.y = 0;
        }
      },
      onContext: (p) => (this.menu = { anchor: { x: p.x, y: p.y, w: 1, h: 1 }, kind: 'folder', folder: f }),
    });
    const mk = `${key}.more`;
    const touch = matchMedia('(hover: none)').matches;
    const show = ui.spring(`${mk}.o`, touch ? 0.6 : ui.hover === key || ui.hover === mk ? 0.75 : 0, { stiffness: 500, damping: 40 });
    const mr = { x: x + colW - 34, y: cy + 14, w: 30, h: 26 };
    if (show > 0.01) ui.icon(`${mk}.ic`, 'more', 20, mr.x + 15, mr.y + 13, alpha(look.deskInk, show));
    ui.region({ id: mk, ...mr, cursor: 'pointer', onClick: () => (this.menu = { anchor: mr, kind: 'folder', folder: f }) });
  }

  private overlays(ui: UI, look: Look) {
    const folder = this.folder;
    const m = this.menu;
    // The menu.
    type Item = { label: string; icon: string; destructive?: boolean; onClick: () => void };
    let items: Item[] = [];
    if (m?.kind === 'move') {
      const sel = this.selection;
      items = [
        ...(folder ? [{ label: '移出文件夹', icon: 'out', onClick: () => this.finish(() => store.move(sel, null)) }] : []),
        ...store.folders.filter((f) => f.id !== folder?.id).map((f) => ({ label: f.name, icon: 'folder', onClick: () => this.finish(() => store.move(sel, f.id)) })),
        {
          label: '新建文件夹并移入',
          icon: 'folderPlus',
          onClick: () => {
            const f = store.createFolder(`文件夹 ${store.folders.length + 1}`);
            this.finish(() => store.move(sel, f.id));
          },
        },
      ];
    } else if (m?.kind === 'work' && m.work) {
      const w = m.work;
      items = [
        {
          label: '重命名',
          icon: 'rename',
          onClick: () => {
            this.name = w.title;
            this.renaming = w;
            this.menu = null;
          },
        },
        ...(w.folderID ? [{ label: '移出文件夹', icon: 'out', onClick: () => this.finish(() => store.move(new Set([w.id]), null)) }] : []),
        ...store.folders.filter((f) => f.id !== w.folderID).map((f) => ({ label: `移到「${f.name}」`, icon: 'folder', onClick: () => this.finish(() => store.move(new Set([w.id]), f.id)) })),
        {
          label: '删除',
          icon: 'trash',
          destructive: true,
          onClick: () => {
            this.deleting = w;
            this.menu = null;
          },
        },
      ];
    } else if (m?.kind === 'folder' && m.folder) {
      const f = m.folder;
      items = [
        {
          label: '重命名',
          icon: 'rename',
          onClick: () => {
            this.name = f.name;
            this.naming = { folder: f };
            this.menu = null;
          },
        },
        { label: '删除文件夹（作品保留）', icon: 'trash', destructive: true, onClick: () => this.finish(() => store.deleteFolder(f.id)) },
      ];
    }
    const menuState = ui.state('g.menu', () => ({ items: [] as Item[], anchor: { x: 0, y: 0, w: 0, h: 0 } as Rect }));
    if (m) {
      menuState.items = items;
      menuState.anchor = m.anchor;
    }
    popover(ui, 'g.menu', {
      open: !!m,
      anchor: menuState.anchor,
      width: menuWidth(ui, menuState.items) + 12,
      padding: 6,
      look,
      onClose: () => (this.menu = null),
      content: (x, y, w) => {
        let cy = y;
        menuState.items.forEach((it, i) => (cy += menuItem(ui, `g.menu.${i}`, x, cy, w, it.label, look, it.onClick, { icon: it.icon, destructive: it.destructive })));
        return cy - y;
      },
    });

    const field = (key: string, placeholder: string, submit: () => void) => (x: number, y: number, w: number) =>
      textField(ui, key, { x, y, w, value: this.name, placeholder, style: SERIF(16), color: [look.night ? 0.95 : 0.11, look.night ? 0.95 : 0.11, look.night ? 0.95 : 0.12, 1], boxed: true, look, onChange: (v) => (this.name = v), onSubmit: submit, autofocus: true });

    const renameWork = () => {
      if (this.renaming && this.name.trim()) store.update({ ...this.renaming, title: this.name.trim() });
      this.renaming = null;
    };
    dialog(ui, 'g.rename', {
      open: !!this.renaming,
      title: '重命名',
      look,
      onClose: () => (this.renaming = null),
      content: field('g.rename.field', '作品名', renameWork),
      buttons: [
        { label: '取消', role: 'cancel', onClick: () => (this.renaming = null) },
        { label: '好', role: 'primary', onClick: renameWork },
      ],
    });
    if (!this.renaming) ui.forget('g.rename.field');

    const nameFolder = () => {
      const n = this.name.trim();
      if (this.naming?.folder) {
        if (n) store.renameFolder(this.naming.folder.id, n);
      } else {
        store.createFolder(n || `文件夹 ${store.folders.length + 1}`);
      }
      this.naming = null;
    };
    dialog(ui, 'g.naming', {
      open: !!this.naming,
      title: this.naming?.folder ? '重命名文件夹' : '新建文件夹',
      look,
      onClose: () => (this.naming = null),
      content: field('g.naming.field', '文件夹名', nameFolder),
      buttons: [
        { label: '取消', role: 'cancel', onClick: () => (this.naming = null) },
        { label: '好', role: 'primary', onClick: nameFolder },
      ],
    });
    if (!this.naming) ui.forget('g.naming.field');

    dialog(ui, 'g.delete', {
      open: !!this.deleting,
      title: `删除「${this.deleting?.title ?? ''}」？`,
      message: '此操作无法撤销。',
      look,
      onClose: () => (this.deleting = null),
      buttons: [
        { label: '取消', role: 'cancel', onClick: () => (this.deleting = null) },
        {
          label: '删除',
          role: 'destructive',
          onClick: () => {
            if (this.deleting) store.delete(new Set([this.deleting.id]));
            this.deleting = null;
          },
        },
      ],
    });

    dialog(ui, 'g.deleteSel', {
      open: this.confirmingDelete,
      title: `删除选中的 ${this.selection.size} 件作品？`,
      message: '此操作无法撤销。',
      look,
      onClose: () => (this.confirmingDelete = false),
      buttons: [
        { label: '取消', role: 'cancel', onClick: () => (this.confirmingDelete = false) },
        {
          label: '删除',
          role: 'destructive',
          onClick: () => {
            this.confirmingDelete = false;
            const sel = this.selection;
            this.finish(() => store.delete(sel));
          },
        },
      ],
    });

    const c = this.creating;
    const start = () => {
      const n = this.creating;
      if (!n) return;
      this.creating = null;
      const work = store.create(n.title.trim() || '无题', n.paperID, { name: '', widthCM: n.size.w, heightCM: n.size.h }, n.guide, this.folder?.id ?? null);
      this.hooks.open(work, null);
    };
    dialog(ui, 'g.new', {
      open: !!c,
      title: '铺一张纸',
      look,
      width: 440,
      onClose: () => (this.creating = null),
      content: (x, y, w) => {
        if (!c) return 0;
        let cy = y;
        cy += textField(ui, 'g.new.title', {
          x,
          y: cy,
          w,
          value: c.title,
          placeholder: '作品名（可不填）',
          style: SERIF(16),
          color: [look.night ? 0.95 : 0.11, look.night ? 0.95 : 0.11, look.night ? 0.95 : 0.12, 1],
          boxed: true,
          look,
          onChange: (v) => (c.title = v),
          onSubmit: start,
        });
        cy += 18;
        cy += paperOptions(ui, 'g.new.paper', x, cy, w, c.paperID, c.guide, look, (id) => (c.paperID = id), (g) => (c.guide = g));
        cy += 18;
        cy += paperSizeOptions(ui, 'g.new.size', x, cy, w, c.size.w, c.size.h, look, (sw, sh) => (c.size = { w: sw, h: sh }));
        return cy - y;
      },
      buttons: [
        { label: '取消', role: 'cancel', onClick: () => (this.creating = null) },
        { label: '开始写', role: 'primary', onClick: start },
      ],
    });
  }
}
