// Port of apps/ios/Hanmo/Gallery/GalleryView.swift onto the canvas: every work a sheet lying on
// the desk, which can be filed into folders (drag a work onto a folder, or select several and
// move them). The works scroll under the glass controls at the top.
import { defaultSheet, findPaper, isReplayable, type Artwork, type InkRecording, type SheetSpec, type WorkFolder } from '@hanmo/core';
import type { Rect } from '../gfx/compositor';
import type { Sprite } from '../gfx/sprites';
import type { PEvent, UI } from '../gfx/ui';
import { alpha, BLUE, deskText, dialog, glassButton, inside, menuItem, menuWidth, pill, popover, resetTip, SANS, SERIF, textField, type Look } from '../gfx/widgets';
import { sheetEditor } from '../desk/sheet-editor';
import { host } from '../host';
import { freeSpan, topEdge } from '../insets';
import { currentDesk } from '../prefs';
import { store } from '../store';

/** The largest rect of this aspect (w/h) inside `box`, centred. */
function fitIn(box: Rect, aspect: number): Rect {
  let w = box.w, h = w / aspect;
  if (h > box.h) {
    h = box.h;
    w = h * aspect;
  }
  return { x: box.x + (box.w - w) / 2, y: box.y + (box.h - h) / 2, w, h };
}

/** A drop shadow under a sheet, and the sheet's corner radius. */
export interface Shade {
  dy: number;
  blur: number;
  a: number;
  radius: number;
}

// One formatter and each date formatted once: making a formatter per caption per frame is slow.
const dateFormat = new Intl.DateTimeFormat('zh-CN', { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' });
const dates = new Map<number, string>();
function formatDate(t: number) {
  let s = dates.get(t);
  if (s === undefined) {
    if (dates.size > 2000) dates.clear();
    s = dateFormat.format(new Date(t));
    dates.set(t, s);
  }
  return s;
}

const TOUCH = matchMedia('(hover: none)');

/** One card of the skeleton shown before the library is read: its key (the card it stands in
 *  for, so the real one takes its place without a jump) and its picture's width over height. */
type Hint = [key: string, aspect: number];
const HINT_KEY = 'hanmo.galleryHint';
/** The skeleton for a first visit, before anything is known: a few sheets of usual shapes. */
const FIRST_HINT: Hint[] = [0.5, 0.72, 1.4, 0.5, 0.72, 1, 0.5, 1.4].map((a, i) => [`skel.${i}`, a]);

/** What the top level of the gallery looked like last time, to lay the skeleton out with. */
function readHint(): Hint[] {
  try {
    const h = JSON.parse(host.kv.get(HINT_KEY) ?? 'null') as Hint[] | null;
    if (Array.isArray(h) && h.every((x) => Array.isArray(x) && typeof x[0] === 'string' && x[1] > 0)) return h;
  } catch {
    // Unreadable: the first-visit skeleton will do.
  }
  return FIRST_HINT;
}

/**
 * Decodes thumbnails into bitmaps, once each. While a work's new thumbnail (after saving) is
 * being decoded, its previous one is shown, so the card never drops to a blank sheet.
 */
interface HeadLayout {
  top: number;
  titleLeft: number;
  titleRight: number;
  stacked: boolean;
  /** The row of controls, and how far it runs. */
  y: number;
  left: number;
  right: number;
}

class Thumbs {
  private pending = new Set<string>();
  private decoded = new Map<string, ImageBitmap>();
  private readyUrls = new Set<string>();
  private failed = new Set<string>();
  /** The newest decoded thumbnail of each work. */
  private shown = new Map<string, string>();
  constructor(private invalidate: () => void) {}

  private decode(url: string) {
    if (this.pending.has(url) || this.decoded.has(url) || this.failed.has(url)) return;
    this.pending.add(url);
    void host
      .bitmapFromURL(url)
      .then((bm) => {
        this.pending.delete(url);
        if (bm) {
          this.decoded.set(url, bm);
          this.readyUrls.add(url);
        } else {
          this.failed.add(url);
        }
        this.invalidate();
      })
      .catch(() => {
        this.pending.delete(url);
        this.failed.add(url);
        this.invalidate();
      });
  }

  /** The current thumbnail of `id` has been decoded (or failed / there is none). */
  ready(url: string | undefined) {
    if (!url) return true;
    if (!this.readyUrls.has(url) && !this.failed.has(url)) this.decode(url);
    return this.readyUrls.has(url) || this.failed.has(url);
  }

  private dropUrl(ui: UI, url: string) {
    this.decoded.get(url)?.close();
    this.decoded.delete(url);
    this.readyUrls.delete(url);
    this.failed.delete(url);
    ui.sprites.drop(`thumb|${url}`);
  }

  get(ui: UI, id: string, url: string | undefined): Sprite | null {
    if (!url) return null;
    const key = `thumb|${url}`;
    let sp = ui.sprites.getExisting(key);
    if (!sp) {
      const bm = this.decoded.get(url);
      if (bm) {
        sp = ui.sprites.image(key, bm);
        // Once uploaded to WebGL, free the uncompressed CPU ImageBitmap immediately.
        bm.close();
        this.decoded.delete(url);
      } else if (!this.failed.has(url)) {
        this.decode(url);
      }
    }
    const prev = this.shown.get(id);
    if (sp) {
      if (prev && prev !== url) {
        this.shown.set(id, url);
        let shared = false;
        for (const u of this.shown.values()) if (u === prev) shared = true;
        if (!shared) this.dropUrl(ui, prev);
      } else {
        this.shown.set(id, url);
      }
      return sp;
    }
    if (prev && prev !== url) {
      const old = ui.sprites.getExisting(`thumb|${prev}`);
      if (old) return old;
    }
    return null;
  }

  prune(ui: UI, liveWorkIDs: Set<string>) {
    for (const [id, url] of this.shown) {
      if (liveWorkIDs.has(id)) continue;
      this.shown.delete(id);
      let shared = false;
      for (const u of this.shown.values()) if (u === url) shared = true;
      if (!shared) this.dropUrl(ui, url);
    }
  }
}

/** `from`: the "···" it opened from, which turns into it. */
type Menu = { anchor: Rect; kind: 'move' | 'work' | 'folder'; work?: Artwork; folder?: WorkFolder; from?: string };

interface NewWork {
  title: string;
  spec: SheetSpec;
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
  /** How far the menu still is from gone, last frame: its "···" stays hidden until it is back. */
  private menuShown = 0;
  /** Where each "···" was last drawn, for its menu to grow out of and go back into. */
  private moreRects = new Map<string, Rect>();
  /** The "···" of this frame's cards, drawn once the cards are. */
  private mores: (() => void)[] = [];
  private drag: { ids: string[]; x: number; y: number; w: number; h: number; sprite: Sprite | null; tint: [number, number, number] } | null = null;
  private dropTarget: string | null = null;
  private dropRects = new Map<string, Rect>();
  /** Where the works are scrolled to (past either end while a finger pulls them there), how fast
   *  they are still going, and the finger that has them: where it has been in the last moments
   *  says how fast it was going when it let go. */
  private scroll = { y: 0, v: 0, max: 0, drag: null as null | { y: number; start: number; trail: { t: number; y: number }[] } };
  /** Sheets packed in columns at their own proportions, without captions, instead of the captioned grid. */
  private waterfall = host.kv.get('hanmo.galleryWaterfall') !== 'false';
  private thumbs: Thumbs;
  /** Where each work's thumbnail was last drawn, for the flight to and from the desk. */
  readonly thumbRects = new Map<string, Rect>();
  /** The shadow each card's picture cast when it was last drawn, for a flight to start from. */
  readonly thumbShades = new Map<string, Shade>();
  /** A work not drawn in its place (it is in flight). */
  hidden: string | null = null;
  /** The skeleton's layout until the library has been read, and the store version it was last
   *  written back at. */
  private hint = readHint();
  private hintVersion = -1;

  constructor(private hooks: { invalidate: () => void; open: (work: Artwork, from: Rect | null) => void; replay: (work: Artwork, recording: InkRecording) => void }) {
    this.thumbs = new Thumbs(hooks.invalidate);
    store.subscribe(hooks.invalidate);
  }

  /** A panel is up over the works (铺纸, a menu, a question), or was until a moment ago. */
  get occupied() {
    return !!(this.creating || this.renaming || this.deleting || this.naming || this.confirmingDelete || this.menu || this.menuShown > 0 || this.drag);
  }

  /** Still moving after a flick. */
  get gliding() {
    const sc = this.scroll;
    return !sc.drag && (Math.abs(sc.v) > 2 || sc.y < 0 || sc.y > sc.max);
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
    return this.thumbs.get(ui, work.id, store.thumbnails.get(work.id));
  }

  /** The work's newest thumbnail is decoded and ready to be shown. */
  /** The shadow under a card's picture when nothing is over it. */
  restingShade(): Shade {
    return this.waterfall ? { dy: 1, blur: 1, a: 0.13, radius: 4 } : { dy: 2, blur: 3, a: 0.2, radius: 6 };
  }

  thumbReady(work: Artwork) {
    return !store.incoming.has(work.id) && this.thumbs.ready(store.thumbnails.get(work.id));
  }

  /** The work cannot be opened, moved or changed yet: its files are still coming in, or its ink is
   *  still being written. */
  private busy(work: Artwork) {
    return store.incoming.has(work.id) || store.preparing.has(work.id) || store.deferred.has(work.id);
  }

  /** The grey of a placeholder, breathing gently. */
  private skeletonFill(ui: UI, look: Look, opacity = 1): [number, number, number, number] {
    ui.wantsFrame = true;
    const pulse = 0.5 + 0.5 * Math.sin((ui.t * 2 * Math.PI) / 1.6);
    return alpha(look.deskInk, (0.09 + 0.06 * pulse) * opacity);
  }

  /** Remembers the shapes of the top level's cards, for the skeleton to take next time. */
  private keepHint(items: { key: string; aspect: number }[]) {
    const v = store.getVersion();
    if (v === this.hintVersion) return;
    this.hintVersion = v;
    const hint = JSON.stringify(items.slice(0, 60).map((it) => [it.key, Math.round(it.aspect * 1000) / 1000]));
    if (host.kv.get(HINT_KEY) !== hint) host.kv.set(HINT_KEY, hint);
  }

  build(ui: UI) {
    const desk = currentDesk();
    const look = desk.look;
    const W = ui.width, H = ui.height;
    if (store.loaded) {
      const live = new Set(store.works.map((w) => w.id));
      this.thumbs.prune(ui, live);
      for (const id of this.thumbShades.keys()) if (!live.has(id)) this.thumbShades.delete(id);
      if (this.selection.size) {
        for (const id of this.selection) if (!live.has(id)) this.selection.delete(id);
      }
      if (this.folderID && !store.folders.some((f) => f.id === this.folderID)) this.folderID = null;
    }
    const folder = this.folder;
    const works = store.worksIn(folder?.id ?? null);
    const folders = folder ? [] : store.folders;
    const ins = host.insets();
    const edge = W < 600 ? 20 : 36;
    const padX = edge + ins.left, padR = edge + ins.right;
    this.dropRects.clear();
    this.thumbRects.clear();

    ui.op({ kind: 'desk', key: 'desk', rect: { x: 0, y: 0, w: W, h: H }, material: desk.material, layout: { w: W, h: H }, name: 'desk' });

    // Layout: one rule for both views, so switching moves each card rather than replacing it.
    const waterfall = this.waterfall;
    const small = W < 600;
    const colMin = small ? 150 : 230;
    const gapX = waterfall ? 12 : small ? 18 : 34, gapY = waterfall ? 12 : 38;
    const innerW = W - padX - padR;
    const cols = Math.max(1, Math.floor((innerW + gapX) / (colMin + gapX)));
    const colW = (innerW - gapX * (cols - 1)) / cols;
    // A card never grows past this, however wide the column.
    const cardW = Math.min(colW, 320);
    const thumbH = small ? 160 : 210;
    type Item = { key: string; aspect: number; folder?: WorkFolder; work?: Artwork };
    // Until the library has been read, a skeleton in the shape it had last time.
    const loading = !store.loaded;
    const items: Item[] = loading
      ? this.hint.map(([key, aspect]) => ({ key, aspect }))
      : [...folders.map((f) => ({ key: `folder.${f.id}`, aspect: 1, folder: f })), ...works.map((w) => ({ key: `card.${w.id}`, aspect: w.widthCM / w.heightCM, work: w }))];
    if (!loading && !folder) this.keepHint(items);
    // The header starts under whatever the host keeps along the top of the window.
    const head = this.headLayout(W, padX, padR);
    const headTop = head.top;
    const gridTop = head.y + 52 + 34;
    const colX = (c: number) => padX + c * (colW + gapX) + (colW - cardW) / 2;
    const frames: Rect[] = [];
    let layoutH = 0;
    if (waterfall) {
      // Each card goes on the shortest column so far.
      const bottoms = new Array(cols).fill(0);
      for (const it of items) {
        let c = 0;
        for (let i = 1; i < cols; i++) if (bottoms[i] < bottoms[c] - 0.5) c = i;
        const h = cardW / it.aspect;
        frames.push({ x: colX(c), y: bottoms[c], w: cardW, h });
        bottoms[c] += h + gapY;
      }
      layoutH = Math.max(0, Math.max(0, ...bottoms) - gapY);
    } else {
      items.forEach((_, i) => frames.push({ x: colX(i % cols), y: Math.floor(i / cols) * (thumbH + 54 + gapY), w: cardW, h: thumbH }));
      layoutH = Math.max(0, Math.ceil(items.length / cols) * (thumbH + 54 + gapY) - gapY);
    }
    const contentH = gridTop + layoutH + 48 + ins.bottom;
    // Captions go at once when the cards start to move and come back once they have landed.
    const caption = ui.spring('g.caption', waterfall ? 0 : 1, waterfall ? { stiffness: 900, damping: 60 } : { stiffness: 120, damping: 24 });

    // Scrolling as a phone's own lists do: the works stay under the finger, pull a little way
    // past either end and come back, and go on after a flick as fast as the finger was going.
    const sc = this.scroll;
    const maxScroll = Math.max(0, contentH - H);
    sc.max = maxScroll;
    if (!sc.drag) {
      const dt = Math.min(ui.dt, 1 / 30);
      const bound = sc.y < 0 ? 0 : sc.y > maxScroll ? maxScroll : null;
      if (bound !== null) {
        // Past an end: drawn back to it, without a bounce.
        const k = 220;
        sc.v += (-k * (sc.y - bound) - 2 * Math.sqrt(k) * sc.v) * dt;
        sc.y += sc.v * dt;
        if (Math.abs(sc.y - bound) < 0.5 && Math.abs(sc.v) < 20) {
          sc.y = bound;
          sc.v = 0;
        }
        ui.wantsFrame = true;
      } else if (Math.abs(sc.v) > 2) {
        const before = sc.y;
        sc.y += sc.v * dt;
        sc.v *= Math.pow(0.998, dt * 1000);
        // Reaching an end at speed, it runs a little past it rather than far.
        if ((sc.y < 0 || sc.y > maxScroll) && before >= 0 && before <= maxScroll) sc.v = Math.max(-1200, Math.min(1200, sc.v * 0.4));
        ui.wantsFrame = true;
      } else sc.v = 0;
    }
    const oy = -sc.y;
    // Pulled past an end the works follow the finger less and less.
    const band = (d: number) => (1 - 1 / ((d * 0.55) / H + 1)) * H;
    const under = (raw: number) => (raw < 0 ? -band(-raw) : raw > maxScroll ? maxScroll + band(raw - maxScroll) : raw);
    // Where a finger would have to have started to hold the works where they are now.
    const unband = (y: number) => {
      const d = y < 0 ? -y : y - maxScroll;
      if (d <= 0) return y;
      const raw = (H * (1 / (1 - Math.min(0.95, d / H)) - 1)) / 0.55;
      return y < 0 ? -raw : maxScroll + raw;
    };
    const letGo = (t: number) => {
      const d = sc.drag;
      sc.drag = null;
      if (!d) return;
      // How fast the finger was going over its last tenth of a second; one that had stopped
      // before it lifted leaves the works where they are.
      const trail = d.trail.filter((s) => t - s.t <= 100);
      const first = trail[0], last = trail[trail.length - 1];
      sc.v = 0;
      if (trail.length >= 2 && t - last.t < 60 && last.t > first.t) {
        const v = (-(last.y - first.y) / (last.t - first.t)) * 1000;
        if (Math.abs(v) > 60) sc.v = Math.max(-7000, Math.min(7000, v));
      }
      ui.wantsFrame = true;
    };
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
        // A finger put down on works still moving stops them there.
        sc.drag = { y: p.e.clientY, start: unband(sc.y), trail: [{ t: p.e.timeStamp, y: p.e.clientY }] };
        sc.v = 0;
      },
      onMove: (p) => {
        const d = sc.drag;
        if (!d) return;
        sc.y = under(d.start - (p.y - d.y));
        d.trail.push({ t: p.e.timeStamp, y: p.y });
        if (d.trail.length > 12) d.trail.shift();
      },
      onUp: (p) => letGo(p.e.timeStamp),
      onCancel: (p) => letGo(p.e.timeStamp),
    });

    // Title, scrolling with the works.
    const titleX = head.titleLeft + (folder && !head.stacked ? 56 : 0);
    const titleStyle = SERIF(folder ? 34 : 40, 700);
    const tw = deskText(ui, 'title', folder ? folder.name : '翰墨', titleStyle, titleX, headTop - 4 + oy + (folder ? 4 : 0), look, { maxWidth: W * 0.45 });
    const count = this.selecting ? `已选 ${this.selection.size} 件` : `${works.length} 件作品`;
    if (loading) ui.rect('count.skel', { x: titleX + tw + 14, y: headTop + 19 + oy, w: 58, h: 14 }, 4, { fill: this.skeletonFill(ui, look) });
    // Not where the view toggle is, on a row too short for both.
    else if (!head.stacked || titleX + tw + 14 + count.length * 14 <= head.titleRight - 52)
      deskText(ui, 'count', count, SERIF(14), titleX + tw + 14, headTop + 18 + oy, look, { opacity: 0.55 });

    if (!items.length && !loading) {
      const cx = W / 2, cy = H / 2;
      deskText(ui, 'empty.h', folder ? '文件夹是空的' : '案上无纸', SERIF(26, 700), cx, cy - 30, look, { align: 'center', opacity: 0.85 });
      deskText(ui, 'empty.p', folder ? '把作品拖到文件夹上，或在这里铺一张新纸。' : '点右上角「铺纸」，开始第一幅字。', SERIF(15), cx, cy + 10, look, { align: 'center', opacity: 0.55 });
    }

    ui.pushClip({ x: 0, y: 0, w: W, h: H });
    items.forEach((it, i) => {
      const f = frames[i];
      // The slide is between places in the layout; the scroll is not part of it, or the cards
      // would trail after the finger instead of staying under it.
      const box = this.slide(ui, it.key, { x: f.x, y: gridTop + f.y, w: f.w, h: f.h });
      box.y += oy;
      const draggingThis = !!it.work && !!this.drag?.ids.includes(it.work.id);
      if (!draggingThis && (box.y > H + 20 || box.y + box.h + 54 < -20)) return;
      if (it.folder) this.folderCard(ui, it.folder, box, caption, look);
      else if (it.work) this.workCard(ui, it.work, box, caption, look);
      else this.skeletonCard(ui, it.key, box, it.aspect, caption, look);
    });
    for (const draw of this.mores) draw();
    this.mores = [];
    ui.popClip();

    this.header(ui, look, head, loading ? 0 : works.length);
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

  /**
   * Where the title and the glass controls sit. The controls go beside the title, or under it
   * where there is no room for both (a phone held upright); either row stops short of a button
   * of the host's that is on it, and uses what is left beside it.
   */
  private headLayout(W: number, padL: number, padR: number): HeadLayout {
    const top = topEdge(34);
    const [titleLeft, titleRight] = freeSpan(top - 6, 54, padL, W - padR);
    const stacked = titleRight - titleLeft < 520;
    const y = top + (stacked ? 56 : 0);
    const [left, right] = stacked ? freeSpan(y, 44, padL, W - padR) : [titleLeft, titleRight];
    return { top, titleLeft, titleRight, stacked, y, left, right };
  }

  private header(ui: UI, look: Look, head: HeadLayout, workCount: number) {
    const y = head.y, padX = head.left;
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
    // Grid or waterfall, beside the pills.
    const viewToggle = !!(store.worksIn(folder?.id ?? null).length || (!folder && store.folders.length)) && !this.selecting;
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
            onClick: () => (this.creating = { title: '', spec: defaultSheet() }),
          },
        ];
    let x = head.right;
    const widths = pills.map((p) => pill(ui, p.key, { x: 0, y, icon: p.icon, label: p.label, look, dry: true }));
    // On a row too short for the words (the smallest phones), the same buttons without them.
    const bare = widths.reduce((a, b) => a + b, 0) + 10 * (pills.length - 1) > head.right - head.left;
    for (let i = pills.length - 1; i >= 0; i--) {
      const p = pills[i];
      const w = bare ? 44 : widths[i];
      x -= w;
      const rect = { x, y, w, h: 44 };
      if (bare) glassButton(ui, p.key, { x, y, icon: p.icon, look, label: p.label, disabled: p.disabled, onClick: (e) => p.onClick(e, rect) });
      else pill(ui, p.key, { x, y, icon: p.icon, label: p.label, look, disabled: p.disabled, onClick: (e) => p.onClick(e, rect) });
      x -= 10;
    }
    if (viewToggle) {
      resetTip(ui, 'g.view');
      // Under the title there is no room for it beside the pills: it goes up beside the title.
      glassButton(ui, 'g.view', {
        x: head.stacked ? head.titleRight - 44 : x - 44,
        // Level with the middle of the title's characters, not with the top of its line.
        y: head.stacked ? head.top + 2 : y,
        icon: this.waterfall ? 'grid' : 'waterfall',
        look,
        label: this.waterfall ? '切换到网格视图' : '切换到瀑布流视图',
        onClick: () => {
          this.waterfall = !this.waterfall;
          host.kv.set('hanmo.galleryWaterfall', String(this.waterfall));
        },
      });
    }
  }

  private thumb(ui: UI, key: string, work: Artwork, box: Rect, look: Look, opts: { lift?: number; radius?: number; faint?: boolean } = {}) {
    const r = fitIn(box, work.widthCM / work.heightCM);
    const lift = opts.lift ?? 0;
    const radius = opts.radius ?? 6;
    // Packed close together, the sheets want a fainter, tighter shadow.
    const base = this.restingShade();
    const shade = { dy: base.dy + 4 * lift, blur: base.blur + 6 * lift, a: base.a + 0.08 * lift, radius };
    this.thumbShades.set(work.id, shade);
    const sp = store.incoming.has(work.id) ? null : this.thumbSprite(ui, work);
    // Its picture is still being read or decoded: a grey placeholder of its shape, which the
    // picture fades in over. (A work with no picture at all is a blank sheet of its paper.)
    const waiting = !sp && (store.incoming.has(work.id) || !this.thumbReady(work));
    const shown = ui.spring(`${key}.pic`, waiting ? 0 : 1, { stiffness: 220, damping: 28 });
    if (shown < 0.999) ui.rect(`${key}.skel`, r, radius, { fill: this.skeletonFill(ui, look, 1 - shown) });
    if (shown > 0.001) {
      ui.rect(`${key}.shadow`, r, radius, { fill: [0, 0, 0, 0], shadow: { dx: 0, dy: shade.dy, blur: shade.blur, color: [0, 0, 0, shade.a * shown] } });
      if (sp) ui.spriteIn(`${key}.img`, sp, r, { radius, opacity: shown });
      else {
        const t = findPaper(work.paperID).tint;
        ui.rect(`${key}.img`, r, radius, { fill: [t.r, t.g, t.b, 1], opacity: shown });
      }
    }
    return r;
  }

  /** Where a card's picture box lies this frame, sliding towards where the layout puts it. */
  private slide(ui: UI, key: string, to: Rect): Rect {
    const o = { stiffness: 170, damping: 22 };
    const st = ui.state(`${key}.placed`, () => ({ seen: false }));
    if (!st.seen) {
      // A card seen for the first time starts where it belongs.
      st.seen = true;
      for (const k of ['x', 'y', 'w', 'h'] as const) ui.settle(`${key}.${k}`, to[k]);
    }
    return { x: ui.spring(`${key}.x`, to.x, o), y: ui.spring(`${key}.y`, to.y, o), w: ui.spring(`${key}.w`, to.w, o), h: ui.spring(`${key}.h`, to.h, o) };
  }

  /** 铺墨中: a pale veil over the card with a ring that fills as the ink is written. */
  private preparingVeil(ui: UI, key: string, r: Rect, progress: number, opacity: number, radius: number) {
    ui.rect(`${key}.veilbg`, r, radius, { fill: [1, 1, 1, 0.55 * opacity] });
    const cx = r.x + r.w / 2, cy = r.y + r.h / 2 - 10;
    const shown = ui.spring(`${key}.ring`, progress, { stiffness: 90, damping: 20 });
    const ink: [number, number, number, number] = [0, 0, 0, 0.75 * opacity];
    // The ring is drawn in hundredths, so a sprite is made at most a hundred times.
    const ring = (part: number) => {
      const steps = Math.round(Math.max(0.03, Math.min(1, part)) * 100);
      return ui.sprites.get(`ring|26|${steps}`, 26, 26, (ctx) => {
        ctx.strokeStyle = '#fff';
        ctx.lineWidth = 3;
        ctx.lineCap = 'round';
        ctx.beginPath();
        ctx.arc(13, 13, 11.5, -Math.PI / 2, -Math.PI / 2 + (2 * Math.PI * steps) / 100);
        ctx.stroke();
      });
    };
    const tint = (c: [number, number, number, number]) => ({ tint: [c[0] * c[3], c[1] * c[3], c[2] * c[3], c[3]] as [number, number, number, number] });
    ui.sprite(`${key}.ringbg`, ring(1), cx - 13, cy - 13, tint([0, 0, 0, 0.15 * opacity]));
    ui.sprite(`${key}.ringfg`, ring(shown), cx - 13, cy - 13, tint(ink));
    ui.text(`${key}.veiltx`, '铺墨中', SERIF(12, 500), cx, cy + 20, ink, { align: 'center' });
  }

  /**
   * The glass "···" under the pointer (always on touch screens) that opens a card's menu, which
   * grows out of it.
   */
  private moreButton(ui: UI, key: string, mr: Rect, look: Look, open: (from: string) => void) {
    const touch = TOUCH.matches;
    const mk = `${key}.more`;
    this.moreRects.set(mk, mr);
    const source = this.menu?.from === mk || (!this.menu && this.menuShown > 0 && ui.state('g.menu', () => ({ from: '' })).from === mk);
    const show = ui.spring(`${mk}.o`, source || touch || ui.hover === key || ui.hover === mk ? 1 : 0, { stiffness: 500, damping: 40 });
    if (show > 0.01 && !(source && this.menuShown > 0)) {
      const pressed = !!ui.pressing(mk);
      const scale = ui.spring(`${mk}.s`, pressed ? 1.12 : ui.hover === mk ? 1.06 : 1, { stiffness: 520, damping: 26 });
      const cx = mr.x + mr.w / 2, cy = mr.y + mr.h / 2, d = mr.w * scale;
      // Drawn after every card (see `build`): with a sheet between each of them and the next, every
      // one would read the page by itself; together they read it once.
      this.mores.push(() => {
        ui.glass(mk, { x: cx - d / 2, y: cy - d / 2, w: d, h: d }, d / 2, 'regular', look.night, { strength: show });
        ui.icon(`${mk}.ic`, 'more', Math.round(18 * scale), cx, cy, look.night ? [1, 1, 1, 0.92 * show] : [0, 0, 0, 0.82 * show]);
      });
    }
    ui.region({ id: mk, ...mr, circle: true, cursor: 'pointer', onClick: () => open(mk) });
  }

  /** A card standing in for one not read yet: a grey sheet, and grey lines for its caption. */
  private skeletonCard(ui: UI, key: string, box: Rect, aspect: number, caption: number, look: Look) {
    const radius = this.waterfall ? 4 : 6;
    const fill = this.skeletonFill(ui, look);
    ui.rect(`${key}.skel`, fitIn(box, aspect), radius, { fill });
    if (caption > 0.01) {
      const cx = box.x + box.w / 2, cy = box.y + box.h + 12;
      ui.rect(`${key}.skel.t`, { x: cx - 36, y: cy + 2, w: 72, h: 14 }, 4, { fill, opacity: caption });
      ui.rect(`${key}.skel.d`, { x: cx - 64, y: cy + 27, w: 128, h: 10 }, 3, { fill, opacity: caption * 0.7 });
    }
  }

  private workCard(ui: UI, w: Artwork, box: Rect, caption: number, look: Look) {
    const key = `card.${w.id}`;
    const selected = this.selection.has(w.id);
    const waterfall = this.waterfall;
    const hov = ui.spring(`${key}.lift`, ui.hover === key && !this.drag ? 1 : 0, { stiffness: 400, damping: 30 });
    let img: Rect;
    if (this.hidden === w.id || this.drag?.ids.includes(w.id)) {
      img = fitIn(box, w.widthCM / w.heightCM);
      if (this.drag?.ids.includes(w.id)) ui.rect(`${key}.ghost`, img, waterfall ? 4 : 6, { stroke: alpha(look.deskInk, 0.3), strokeWidth: 1.5 });
    } else {
      img = this.thumb(ui, key, w, box, look, { lift: hov, radius: waterfall ? 4 : 6, faint: waterfall });
    }
    this.thumbRects.set(w.id, img);
    if (store.isSample(w) && this.hidden !== w.id && !this.drag?.ids.includes(w.id)) {
      // 示例, as the app marks them: a small dark capsule in the corner of the sheet.
      const tw = ui.sprites.measure('示例', SANS(11, 600)).width;
      const mr = { x: img.x + 7, y: img.y + 7, w: tw + 14, h: 20 };
      ui.rect(`${key}.sample`, mr, 10, { fill: [0, 0, 0, 0.45] });
      ui.text(`${key}.sample.t`, '示例', SANS(11, 600), mr.x + 7, mr.y + 3, [1, 1, 1, 1]);
    }
    // Its ink is still being written from the recording: it cannot be opened yet.
    const preparing = store.preparing.get(w.id);
    const veil = ui.spring(`${key}.veil`, preparing !== undefined ? 1 : 0, { stiffness: 120, damping: 24 });
    if (veil > 0.01) this.preparingVeil(ui, key, img, preparing ?? 1, veil, waterfall ? 4 : 6);
    if (this.selecting) {
      const mx = img.x + img.w - 34, my = img.y + img.h - 34;
      ui.rect(`${key}.mark`, { x: mx, y: my, w: 26, h: 26 }, 13, { fill: selected ? BLUE : [0, 0, 0, 0.25], stroke: [1, 1, 1, 1], strokeWidth: 2, shadow: { dx: 0, dy: 1, blur: 2, color: [0, 0, 0, 0.3] } });
      if (selected) ui.icon(`${key}.check`, 'check', 16, mx + 13, my + 13, [1, 1, 1, 1], 2.6);
    }
    const cy = box.y + box.h + 12;
    if (caption > 0.01) {
      deskText(ui, `${key}.t`, w.title, SERIF(16, 700), box.x + box.w / 2, cy, look, { align: 'center', maxWidth: box.w - 40, opacity: caption });
      deskText(ui, `${key}.d`, `${findPaper(w.paperID).name} · ${w.widthCM}×${w.heightCM} · ${formatDate(w.updatedAt)}`, SERIF(12), box.x + box.w / 2, cy + 25, look, {
        align: 'center',
        opacity: 0.5 * caption,
        maxWidth: box.w,
      });
    }
    const card = waterfall ? img : { x: box.x, y: box.y, w: box.w, h: box.h + 54 };
    ui.region({
      id: key,
      ...card,
      cursor: 'pointer',
      handOff: 'grid.scroll',
      onClick: () => {
        if (this.selecting) {
          if (store.incoming.has(w.id)) return;
          const next = new Set(this.selection);
          if (selected) next.delete(w.id);
          else next.add(w.id);
          this.selection = next;
        } else if (!this.busy(w)) {
          this.hooks.open(w, img);
        }
      },
      onContext: (p) => {
        if (!this.busy(w)) this.menu = { anchor: { x: p.x, y: p.y, w: 1, h: 1 }, kind: 'work', work: w };
      },
      onDragStart: (p) => {
        if (this.busy(w)) return false;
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
    if (!this.selecting) {
      // Without captions the button sits on the sheet itself.
      const mr = waterfall ? { x: img.x + img.w - 36, y: img.y + 8, w: 28, h: 28 } : { x: box.x + box.w - 32, y: cy + 13, w: 28, h: 28 };
      if (!this.busy(w)) this.moreButton(ui, key, mr, look, (from) => (this.menu = { anchor: mr, kind: 'work', work: w, from }));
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

  /** The folder as a manila folder with its first sheets peeking out, for the captioned grid. */
  private folderArtwork(ui: UI, key: string, inside_: Artwork[], box: Rect, drop: number, opacity: number) {
    const cx = box.x + box.w / 2;
    const fw = Math.min(220, box.w - 10);
    const k = (fw / 220) * (0.9 + 0.1 * opacity);
    const bottom = box.y + box.h;
    ui.spriteIn(`${key}.back`, this.folderArt(ui, 'back'), { x: cx - (220 * k) / 2, y: bottom - 18 - 160 * k, w: 220 * k, h: 160 * k }, { opacity });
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
      ui.rect(`${key}.s${i}.sh`, { x: sx, y: sy, w: tw, h: th }, 3, { fill: [0, 0, 0, 0], shadow: { dx: 0, dy: 1, blur: 3, color: [0, 0, 0, 0.2] }, rotate: rot, opacity });
      if (sp) ui.spriteIn(`${key}.s${i}`, sp, { x: sx, y: sy, w: tw, h: th }, { rotate: rot, radius: 3, opacity });
      else {
        const t = findPaper(w.paperID).tint;
        ui.rect(`${key}.s${i}`, { x: sx, y: sy, w: tw, h: th }, 3, { fill: [t.r, t.g, t.b, 1], rotate: rot, opacity });
      }
    });
    const s = 1 + 0.05 * drop;
    const front = { x: cx - (220 * k * s) / 2, y: bottom - 10 - 120 * k * s, w: 220 * k * s, h: 120 * k * s };
    ui.spriteIn(`${key}.front`, this.folderArt(ui, 'front'), front, { tint: [1 + 0.12 * drop, 1 + 0.12 * drop, 1 + 0.12 * drop, 1], opacity });
  }

  /** The folder in the waterfall: a square glass tray showing its first four sheets, two by two. */
  private folderTile(ui: UI, key: string, inside_: Artwork[], box: Rect, drop: number, opacity: number, look: Look) {
    const s = (0.9 + 0.1 * opacity) * (1 + 0.04 * drop);
    const side = Math.min(box.w, box.h) * s;
    const r = { x: box.x + box.w / 2 - side / 2, y: box.y + box.h / 2 - side / 2, w: side, h: side };
    const cream = look.deskInk;
    ui.glass(`${key}.tray`, r, 22 * s, 'regular', look.night, { tint: [cream[0], cream[1], cream[2], 0.08], strength: opacity });
    ui.rect(`${key}.rim`, r, 22 * s, { stroke: alpha(cream, 0.2 * opacity), strokeWidth: 1 });
    const pad = 14 * s, gap = 10 * s;
    const cell = (side - 2 * pad - gap) / 2;
    if (!inside_.length) {
      ui.icon(`${key}.empty`, 'tray', Math.round(30 * s), r.x + side / 2, r.y + side / 2, alpha(cream, 0.35 * opacity), 1.4);
      return;
    }
    for (let i = 0; i < 4; i++) {
      const cr = { x: r.x + pad + (i % 2) * (cell + gap), y: r.y + pad + Math.floor(i / 2) * (cell + gap), w: cell, h: cell };
      const w = inside_[i];
      if (!w) {
        ui.rect(`${key}.c${i}`, cr, 8 * s, { fill: alpha(cream, 0.07 * opacity) });
        continue;
      }
      ui.rect(`${key}.c${i}.sh`, cr, 8 * s, { fill: [0, 0, 0, 0], shadow: { dx: 0, dy: 1, blur: 1, color: [0, 0, 0, 0.13] }, opacity });
      const sp = this.thumbSprite(ui, w);
      if (sp) {
        // Each sheet cropped to a square, so the four sit in an even grid.
        const a = w.widthCM / w.heightCM;
        const uv: [number, number, number, number] = a > 1 ? [(1 - 1 / a) / 2, 0, 1 - (1 - 1 / a) / 2, 1] : [0, (1 - a) / 2, 1, 1 - (1 - a) / 2];
        ui.spriteIn(`${key}.c${i}`, sp, cr, { uv, radius: 8 * s, opacity });
      } else {
        const t = findPaper(w.paperID).tint;
        ui.rect(`${key}.c${i}`, cr, 8 * s, { fill: [t.r, t.g, t.b, 1], opacity });
      }
    }
  }

  private folderCard(ui: UI, f: WorkFolder, box: Rect, caption: number, look: Look) {
    const key = `folder.${f.id}`;
    const inside_ = store.worksIn(f.id);
    const drop = ui.spring(`${key}.drop`, this.dropTarget === f.id ? 1 : 0);
    const tile = ui.spring(`${key}.tile`, this.waterfall ? 1 : 0, { stiffness: 260, damping: 26 });
    if (tile < 0.99) this.folderArtwork(ui, key, inside_, box, drop, 1 - tile);
    if (tile > 0.01) this.folderTile(ui, key, inside_, box, drop, tile, look);
    const cx = box.x + box.w / 2;
    const cy = box.y + box.h + 12;
    if (caption > 0.01) {
      deskText(ui, `${key}.t`, f.name, SERIF(16, 700), cx, cy, look, { align: 'center', maxWidth: box.w - 40, opacity: caption });
      deskText(ui, `${key}.d`, `${inside_.length} 件作品`, SERIF(12), cx, cy + 25, look, { align: 'center', opacity: 0.5 * caption });
    }
    const card = this.waterfall ? box : { x: box.x, y: box.y, w: box.w, h: box.h + 54 };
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
    const mr = this.waterfall ? { x: box.x + box.w - 40, y: box.y + 10, w: 28, h: 28 } : { x: box.x + box.w - 32, y: cy + 13, w: 28, h: 28 };
    this.moreButton(ui, key, mr, look, (from) => (this.menu = { anchor: mr, kind: 'folder', folder: f, from }));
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
        ...(w.replayable
          ? [
              {
                label: '书写回放',
                icon: 'replay',
                onClick: () =>
                  this.finish(() => {
                    void store.loadRecording(w).then((r) => {
                      if (r && isReplayable(r)) this.hooks.replay(w, r);
                    });
                  }),
              },
            ]
          : []),
        { label: '复制一份', icon: 'duplicate', onClick: () => this.finish(() => store.duplicate(w)) },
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
    const menuState = ui.state('g.menu', () => ({ items: [] as Item[], anchor: { x: 0, y: 0, w: 0, h: 0 } as Rect, from: '' }));
    if (m) {
      menuState.items = items;
      menuState.anchor = m.anchor;
      menuState.from = m.from ?? '';
    }
    // It grows out of (and goes back into) its "···" where that is now, scrolled or not.
    const from = menuState.from ? this.moreRects.get(menuState.from) : undefined;
    const anchor = from ?? menuState.anchor;
    this.menuShown = popover(ui, 'g.menu', {
      open: !!m,
      anchor,
      width: menuWidth(ui, menuState.items) + 12,
      padding: 6,
      look,
      morph: { radius: Math.min(anchor.w, anchor.h) / 2, icon: from ? 'more' : undefined, align: 'right' },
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
      const { spec } = n;
      const work = store.create(n.title.trim() || '无题', spec.paperID, { name: '', widthCM: spec.widthCM, heightCM: spec.heightCM }, { ...spec.guide }, this.folder?.id ?? null);
      this.hooks.open(work, null);
    };
    sheetEditor(ui, 'g.new', {
      open: !!c,
      title: '铺一张纸',
      spec: c?.spec ?? defaultSheet(),
      onChange: (next) => c && (c.spec = next),
      desk: currentDesk(),
      confirm: '开始写',
      onConfirm: start,
      onCancel: () => (this.creating = null),
      name: c ? { value: c.title, placeholder: '作品名（可不填）', onChange: (v) => (c.title = v) } : undefined,
    });
  }
}
