// Port of apps/ios/Hanmo/Desk/PlaybackView.swift: 书写回放. The work is written again on a
// blank sheet, in its original stroke order and rhythm, at 1–8×.
import { BrushState, findPaper, type Artwork, type InkRecording } from '@hanmo/core';
import type { Compositor, Rect } from '../gfx/compositor';
import type { UI } from '../gfx/ui';
import { alpha, deskText, glassButton, SANS, SERIF } from '../gfx/widgets';
import { host } from '../host';
import { freeSpan, topEdge } from '../insets';
import { currentDesk } from '../prefs';
import { PaperScene } from './paper';

const SPEEDS = [1, 2, 4, 8];

function clock(seconds: number) {
  const s = Math.max(0, Math.floor(seconds));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
}

export class PlaybackScreen {
  readonly paper: PaperScene;
  private speed = 1;
  private loaded = false;

  constructor(
    private gfx: Compositor,
    readonly artwork: Artwork,
    private recording: InkRecording,
    private hooks: { invalidate: () => void; close: () => void },
  ) {
    // A brush of its own, so playing back leaves the one on the desk as it was.
    this.paper = new PaperScene(gfx.gl, new BrushState(), { onHistory: hooks.invalidate, onWake: hooks.invalidate });
    this.paper.dpr = gfx.dpr;
    this.paper.setPaper(findPaper(artwork.paperID));
    this.paper.setGuide(artwork.guide);
    this.paper.setDecor(artwork.decor);
  }

  dispose() {
    this.paper.dispose();
  }

  private area(w: number, h: number): Rect {
    // Under the title, over the controls, and inside what the host keeps of the edges.
    const ins = host.insets();
    const top = topEdge(12) + 52;
    return { x: ins.left, y: top, w: w - ins.left - ins.right, h: h - top - 84 - ins.bottom };
  }

  get active() {
    return this.paper.active;
  }

  step() {
    const p = this.paper;
    p.dpr = this.gfx.dpr;
    if (!this.loaded && p.area.w > 1) {
      // Laid out once the sheet knows how much room it has.
      p.layOut(this.artwork.widthCM, this.artwork.heightCM, null);
      p.playbackSpeed = this.speed;
      p.play(this.recording);
      this.loaded = true;
    }
    if (p.ready && p.active) {
      const res = p.step();
      if (res.full) this.gfx.report('paper', p.bounds);
      for (const r of res.rects) this.gfx.reportDevice('paper', r);
    }
  }

  escape() {
    this.hooks.close();
    return true;
  }

  togglePlaying() {
    const p = this.paper;
    if (p.isPlaying) p.setPaused(true);
    else if (p.playLength > 0 && p.playhead >= p.playLength) p.restart();
    else p.setPaused(false);
  }

  build(ui: UI) {
    const desk = currentDesk();
    const look = desk.look;
    const W = ui.width, H = ui.height;
    const area = this.area(W, H);
    this.paper.setArea(area);
    ui.op({ kind: 'desk', key: 'desk', rect: { x: 0, y: 0, w: W, h: H }, material: desk.material, layout: { w: W, h: H }, name: 'desk' });

    const p = this.paper;
    if (p.ready) {
      ui.custom('paper', p.sheetRect, p.bounds, p, `${p.renderer.width}x${p.renderer.height}`);
      // The pen does not write here; fingers and the wheel still zoom and slide the sheet.
      ui.region({
        id: 'sheet',
        ...area,
        onDown: (e) => {
          p.onDown(e);
          return true;
        },
        onMove: p.onMove,
        onUp: p.onUp,
        onCancel: p.onCancel,
        onWheel: (e) => p.onWheel(e),
      });
    }

    // Header: close, the title, and putting the zoom back.
    const top = topEdge(12);
    const ins = host.insets();
    const [left, right] = freeSpan(top, 44, 12 + ins.left, W - 12 - ins.right);
    glassButton(ui, 'pb.close', { x: left, y: top, icon: 'close', look, label: '关闭回放', onClick: () => this.hooks.close() });
    deskText(ui, 'pb.title', this.artwork.title || '未命名', SERIF(18, 600), left + 60, top + 11, look, { maxWidth: right - left - 136 });
    if (p.zoomed) glassButton(ui, 'pb.zoom', { x: right - 44, y: top, icon: 'shrink', look, label: '还原缩放', onClick: () => p.resetZoom() });

    // Controls along the bottom, in a glass capsule.
    const playing = p.isPlaying;
    const barW = Math.max(80, Math.min(260, W - 320));
    const cw = 14 + 36 + 8 + 40 + 14 + barW + 14 + 86 + 8 + 44 + 14;
    const ch = 56;
    const cx = W / 2 - cw / 2, cy = H - 24 - ins.bottom - ch;
    ui.glass('pb.controls', { x: cx, y: cy, w: cw, h: ch }, ch / 2, 'regular', look.night);
    const ink: [number, number, number, number] = look.night ? [1, 1, 1, 0.92] : [0, 0, 0, 0.82];
    const mid = cy + ch / 2;
    let x = cx + 14;
    const iconButton = (key: string, icon: string, size: number, iconSize: number, onClick: () => void) => {
      const hovered = ui.hover === key;
      ui.icon(`${key}.icon`, icon, iconSize, x + size / 2, mid, alpha(ink, hovered ? 1 : 0.85), 2.2);
      ui.region({ id: key, x, y: mid - size / 2, w: size, h: size, circle: true, cursor: 'pointer', onClick });
      x += size;
    };
    // 从头播放, then 播放 / 暂停.
    iconButton('pb.restart', 'restart', 36, 18, () => p.restart());
    x += 8;
    iconButton('pb.play', playing ? 'pause' : 'play', 40, 20, () => this.togglePlaying());
    x += 14;
    const length = Math.max(p.playLength, 0.01);
    const done = Math.min(1, p.playhead / length);
    ui.rect('pb.track', { x, y: mid - 2, w: barW, h: 4 }, 2, { fill: alpha(ink, 0.18) });
    if (done > 0) ui.rect('pb.fill', { x, y: mid - 2, w: Math.max(4, barW * done), h: 4 }, 2, { fill: ink });
    x += barW + 14;
    ui.text('pb.time', `${clock(p.playhead)} / ${clock(p.playLength)}`, SANS(13), x, mid - 9, alpha(ink, 0.6));
    x += 86 + 8;
    const sk = 'pb.speed';
    ui.text(`${sk}.label`, `${this.speed}×`, SANS(15, 600), x + 22, mid - 10, alpha(ink, ui.hover === sk ? 1 : 0.85), { align: 'center' });
    ui.region({
      id: sk,
      x,
      y: mid - 18,
      w: 44,
      h: 36,
      cursor: 'pointer',
      onClick: () => {
        this.speed = SPEEDS[(SPEEDS.indexOf(this.speed) + 1) % SPEEDS.length];
        p.playbackSpeed = this.speed;
      },
    });
    // The bar and clock move while it plays.
    if (playing) ui.wantsFrame = true;
  }
}
