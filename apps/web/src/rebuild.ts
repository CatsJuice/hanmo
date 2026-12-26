// Port of apps/ios/Hanmo/Ink/InkRebuild.swift: writes a recording onto a blank sheet of its own,
// off screen, and hands back the settled ink. This is how the sample works get their ink: only
// their recordings come with the site, and the ink is written the first time it is opened.
import { BrushState, findPaper, InkPlayer, simulationSize, StrokeEngine, type Artwork, type InkRecording } from '@hanmo/core';
import { createContext, PaperRenderer } from '@hanmo/render';
import { whenIdle } from './activity';
import { decorPicture } from './desk/decor';
import { WEB_SIM_PIXELS } from './desk/paper';

export interface RebuiltInk {
  ink: Uint16Array;
  fine: ArrayBuffer;
  width: number;
  height: number;
}

/** For work the visitor is waiting on (a sample being put back on the desk): only lets the page
 *  draw a frame between slices, and takes a slice of about a frame. */
const yieldBriefly = () => new Promise<number>((resolve) => setTimeout(() => resolve(14), 0));

/** Lets the page breathe between slices of work, and waits out whatever the visitor is doing (and
 *  the desk entirely): a slice holds the thread and the GPU, which a scroll or a stroke would feel.
 *  Says how long the next slice may take: the browser's idle time, within reason. */
const yieldToPage = () =>
  new Promise<void>((resolve) => setTimeout(resolve, 0))
    .then(() => whenIdle())
    .then((ms) => Math.max(4, Math.min(12, ms)));

/**
 * Plays `recording` on a sheet the size of `work` as fast as the page allows, a slice at a time
 * so the page stays responsive. `progress` is told how far along it is, 0…1, now and then.
 * `cancelled` stops it early (the work was deleted).
 * `urgent`: the visitor is waiting for it, so it does not wait for the page to be left alone.
 */
export async function rebuildInk(work: Artwork, recording: InkRecording, progress?: (p: number) => void, cancelled?: () => boolean, urgent = false): Promise<RebuiltInk | null> {
  const pause = urgent ? yieldBriefly : yieldToPage;
  // A context of its own, so nothing here disturbs the page's drawing state.
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = 1;
  const gl = createContext(canvas);
  const renderer = new PaperRenderer(gl);
  try {
    renderer.fineBudget = 8_000_000;
    renderer.paper = findPaper(work.paperID);
    renderer.guide = { ...work.guide };
    const maxTex = gl.getParameter(gl.MAX_TEXTURE_SIZE) as number;
    const size = simulationSize(work.widthCM, work.heightCM, WEB_SIM_PIXELS, maxTex);
    // The detail layer as the desk would make it on this screen (see PaperScene.layOut).
    const dpr = Math.min(2, devicePixelRatio || 1);
    renderer.resize(size.width, size.height, ((96 / 2.54) * dpr) / size.pxPerCM);
    renderer.pxPerCM = size.pxPerCM;
    const engine = new StrokeEngine(new BrushState());
    engine.paper = renderer.paper;
    engine.pxPerCM = size.pxPerCM;
    const player = new InkPlayer(
      recording,
      size.width / Math.max(1, recording.width),
      size.height / Math.max(1, recording.height),
    );

    let clock = 0;
    const step = (dt: number) => {
      if (player.clock < player.duration) player.advance(dt, engine, renderer, clock);
      const pending = engine.takeStamps();
      renderer.applyStamps(pending.contact, pending.seep, pending.min, pending.max, clock);
      renderer.simulate(dt, clock);
      clock += dt;
    };
    const dt = 1 / 120;
    let slice = await pause();
    // Drying takes the last fifth of the bar.
    while (player.clock < player.duration) {
      const until = performance.now() + slice;
      while (player.clock < player.duration && performance.now() < until) step(dt);
      progress?.((0.8 * player.clock) / Math.max(player.duration, 0.01));
      // Wait for the GPU, or it queues up work faster than it does it.
      gl.finish();
      slice = await pause();
      if (cancelled?.()) return null;
    }
    // Let every last drop settle and dry (at <= 8/240s per step so simulation never drops residual dt).
    const dryDT = 1 / 30;
    let waited = 0;
    while (renderer.isWet && waited < 150) {
      const until = performance.now() + slice;
      while (renderer.isWet && waited < 150 && performance.now() < until) {
        step(dryDT);
        waited += dryDT;
      }
      progress?.(0.8 + 0.2 * Math.min(1, waited / 30));
      gl.finish();
      slice = await pause();
      if (cancelled?.()) return null;
    }
    const reading = renderer.inkData();
    if (!reading) return null;
    const [ink, fine] = await Promise.all([reading, renderer.fineData()]);
    progress?.(1);
    return { ink, fine, width: renderer.width, height: renderer.height };
  } finally {
    renderer.dispose();
    gl.getExtension('WEBGL_lose_context')?.loseContext();
  }
}

/**
 * A picture of a work from its saved ink, drawn off screen: its thumbnail, without whatever lay
 * on the strokes when the last one was taken (snow).
 */
export async function inkPicture(work: Artwork, ink: Uint16Array, fine: ArrayBuffer | null, maxSide: number): Promise<Blob | null> {
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = 1;
  const gl = createContext(canvas);
  const renderer = new PaperRenderer(gl);
  try {
    renderer.fineBudget = 8_000_000;
    renderer.paper = findPaper(work.paperID);
    renderer.guide = { ...work.guide };
    const maxTex = gl.getParameter(gl.MAX_TEXTURE_SIZE) as number;
    const size = simulationSize(work.widthCM, work.heightCM, WEB_SIM_PIXELS, maxTex);
    if (size.width !== work.inkWidth || size.height !== work.inkHeight) return null;
    const dpr = Math.min(2, devicePixelRatio || 1);
    renderer.resize(size.width, size.height, ((96 / 2.54) * dpr) / size.pxPerCM);
    renderer.pxPerCM = size.pxPerCM;
    renderer.loadInk(ink);
    if (fine) renderer.loadFine(fine);
    const decor = await decorPicture(work.decor, work.widthCM, work.heightCM, work.guide, Math.min(4096, maxSide * 2));
    if (decor) {
      renderer.setDecorImage(decor);
      decor.close();
    }
    const img = renderer.image(maxSide, true);
    if (!img) return null;
    const c = document.createElement('canvas');
    c.width = img.width;
    c.height = img.height;
    c.getContext('2d')!.putImageData(img, 0, 0);
    return await new Promise((resolve) => c.toBlob(resolve, 'image/jpeg', 0.85));
  } finally {
    renderer.dispose();
    gl.getExtension('WEBGL_lose_context')?.loseContext();
  }
}
