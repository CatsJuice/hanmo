// Port of apps/ios/Hanmo/Ink/InkRebuild.swift: writes a recording onto a blank sheet of its own,
// off screen, and hands back the settled ink. This is how the sample works get their ink: only
// their recordings come with the site, and the ink is written the first time it is opened.
import { BrushState, findPaper, InkPlayer, simulationSize, StrokeEngine, type Artwork, type InkRecording } from '@hanmo/core';
import { createContext, PaperRenderer, paperShaders, prebuild, type GL } from '@hanmo/render';
import { whenIdle } from './activity';
import { WEB_SIM_PIXELS } from './desk/paper';

export interface RebuiltInk {
  ink: Uint16Array;
  fine: ArrayBuffer;
  width: number;
  height: number;
}

// One context for every work written, kept until `releaseRebuildContext`: each new context would
// build all the sheet's shaders again.
let shared: GL | null = null;

async function context(): Promise<GL> {
  if (shared && !shared.isContextLost()) return shared;
  // A context of its own, so nothing here disturbs the page's drawing state.
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = 1;
  const gl = createContext(canvas);
  for (const [vs, fs] of paperShaders()) await prebuild(gl, vs, fs);
  shared = gl;
  return gl;
}

/** Lets go of the context once there is nothing more to write. */
export function releaseRebuildContext() {
  shared?.getExtension('WEBGL_lose_context')?.loseContext();
  shared = null;
}

/** Just after the page has handed over a frame: what is done now has until the next to finish. */
const afterFrame = () => new Promise<void>((resolve) => requestAnimationFrame(() => setTimeout(resolve, 0)));

/** Resolves once the GPU has done all `gl` was given, without holding the page up meanwhile. */
async function drained(gl: GL) {
  const sync = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0);
  gl.flush();
  if (!sync) return;
  while (!gl.isContextLost() && gl.clientWaitSync(sync, 0, 0) === gl.TIMEOUT_EXPIRED) await new Promise((resolve) => setTimeout(resolve, 1));
  gl.deleteSync(sync);
}

/**
 * Plays `recording` on a sheet the size of `work`, a slice each display frame while the page is
 * left alone. The GPU is shared with the page, so a slice is sized by how long the GPU takes over
 * it, not by how long it takes to hand it over: handed over in one go, a few hundred steps of the
 * simulation keep the GPU, and so the page, busy for a good part of a second. `progress` is told
 * how far along it is, 0…1, now and then. `cancelled` stops it early (the work was deleted).
 * `urgent` (the visitor is waiting for this work) gives it bigger slices and no pauses.
 */
export async function rebuildInk(
  work: Artwork,
  recording: InkRecording,
  progress?: (p: number) => void,
  cancelled?: () => boolean,
  urgent?: () => boolean,
): Promise<RebuiltInk | null> {
  const gl = await context();
  const renderer = new PaperRenderer(gl);
  let inFlight: WebGLSync | null = null;
  try {
    renderer.fineBudget = 8_000_000;
    renderer.paper = findPaper(work.paperID);
    renderer.guide = { ...work.guide };
    const size = simulationSize(work.widthCM, work.heightCM, WEB_SIM_PIXELS);
    // The detail layer as the desk would make it on this screen (see PaperScene.layOut).
    const dpr = Math.min(2, devicePixelRatio || 1);
    renderer.resize(size.width, size.height, ((96 / 2.54) * dpr) / size.pxPerCM);
    const engine = new StrokeEngine(new BrushState());
    engine.paper = renderer.paper;
    engine.pxPerCM = size.pxPerCM;
    const player = new InkPlayer(recording, size.width / Math.max(1, recording.width));

    let clock = 0;
    const step = (dt: number) => {
      if (player.clock < player.duration) player.advance(dt, engine, renderer);
      const pending = engine.takeStamps();
      renderer.applyStamps(pending.contact, pending.seep, pending.min, pending.max, clock);
      renderer.simulate(dt, clock);
      clock += dt;
    };

    // How many calls of `step` go into a slice. Left alone, one slice goes to the GPU each display
    // frame and the next waits until it is done: when it is not done by the next frame the GPU had
    // too much (the page's frame waits behind it), so slices shrink; when it is, they grow a little.
    // Waiting for the visitor, slices are timed instead and may hold the GPU for a few frames.
    let budget = 2;
    const slice = async (more: () => boolean, dt: number) => {
      let hurry = false;
      for (;;) {
        hurry = urgent?.() ?? false;
        if (hurry) {
          // Everything before the new fence is done once it is, the last slice too.
          if (inFlight) {
            await drained(gl);
            if (!gl.isContextLost()) gl.deleteSync(inFlight);
            inFlight = null;
          }
          break;
        }
        await afterFrame();
        await whenIdle();
        if (gl.isContextLost() || !inFlight) break;
        if (gl.clientWaitSync(inFlight, 0, 0) === gl.TIMEOUT_EXPIRED) {
          budget = Math.max(1, budget * 0.7);
          continue;
        }
        gl.deleteSync(inFlight);
        inFlight = null;
        budget = Math.min(200, budget * 1.1 + 0.5);
        break;
      }
      const began = performance.now();
      const n = Math.max(1, Math.round(budget));
      for (let i = 0; i < n && more(); i++) step(dt);
      if (hurry) {
        await drained(gl);
        const took = performance.now() - began;
        budget = Math.min(200, Math.max(1, budget * Math.min(2, Math.max(0.5, 40 / Math.max(took, 1)))));
      } else {
        inFlight = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0);
        gl.flush();
      }
    };

    const dt = 1 / 60;
    // Drying takes the last fifth of the bar.
    while (player.clock < player.duration) {
      await slice(() => player.clock < player.duration, dt);
      progress?.((0.8 * player.clock) / Math.max(player.duration, 0.01));
      if (cancelled?.() || gl.isContextLost()) return null;
    }
    // Let every last drop settle and dry.
    const dryFrom = clock;
    const drying = () => renderer.isWet && clock - dryFrom < 150;
    while (drying()) {
      await slice(drying, 0.05);
      progress?.(0.8 + 0.2 * Math.min(1, (clock - dryFrom) / 30));
      if (cancelled?.() || gl.isContextLost()) return null;
    }
    const reading = renderer.inkData();
    if (!reading) return null;
    const [ink, fine] = await Promise.all([reading, renderer.fineData()]);
    progress?.(1);
    return { ink, fine, width: renderer.width, height: renderer.height };
  } finally {
    if (inFlight && !gl.isContextLost()) gl.deleteSync(inFlight);
    renderer.dispose();
  }
}
