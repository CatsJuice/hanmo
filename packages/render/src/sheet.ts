// A blank sheet of paper with its guides, painted straight into a texture of the context that
// shows it: the same two shaders the sheet on the desk is laid and drawn with (so it looks the
// same), without the sheet's ink and water textures, which a blank sheet has no use for, and
// without reading anything back from the GPU.
import { guideIndex, guideLayout, type GuideConfig, type PaperKind } from '@hanmo/core';
import { drawFullscreen, FULLSCREEN_VS, maxTextureSize, Program, type GL } from './gl';
import * as S from './shaders/paper';

/** A painted sheet. Its first row is the sheet's bottom (draw it with v flipped). */
export interface SheetPicture {
  tex: WebGLTexture;
  fbo: WebGLFramebuffer;
  w: number;
  h: number;
}

interface Fibre {
  tex: WebGLTexture;
  fbo: WebGLFramebuffer;
  w: number;
  h: number;
  paper: string;
}

/** The shaders a blank sheet is painted with, for building them ahead of the first one. */
export const sheetShaders = (): [string, string][] => [
  [FULLSCREEN_VS, S.PAPERGEN_FS],
  [FULLSCREEN_VS, S.COMPOSITE_FS],
];

export class SheetPainter {
  private gen: Program;
  private compositeP: Program;
  private vao: WebGLVertexArrayObject;
  /** Stands in for the ink, water and detail of a sheet nothing has been written on. */
  private none: WebGLTexture;
  private fibre: Fibre | null = null;

  constructor(readonly gl: GL) {
    this.gen = new Program(gl, FULLSCREEN_VS, S.PAPERGEN_FS);
    this.compositeP = new Program(gl, FULLSCREEN_VS, S.COMPOSITE_FS);
    this.vao = gl.createVertexArray()!;
    this.none = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, this.none);
    // Storage starts out as zeros.
    gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, 1, 1);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
  }

  /** The paper's fibres at the size the sheet is simulated at, made again only when that changes. */
  private fibres(paper: PaperKind, w: number, h: number): Fibre {
    const gl = this.gl;
    let f = this.fibre;
    if (f && f.w === w && f.h === h && f.paper === paper.id) return f;
    if (!f || f.w !== w || f.h !== h) {
      if (f) {
        gl.deleteTexture(f.tex);
        gl.deleteFramebuffer(f.fbo);
      }
      const tex = gl.createTexture()!;
      gl.bindTexture(gl.TEXTURE_2D, tex);
      gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, w, h);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      const fbo = gl.createFramebuffer()!;
      gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
      f = this.fibre = { tex, fbo, w, h, paper: '' };
    }
    // As PaperRenderer.regeneratePaper.
    let seed = 0;
    for (const ch of paper.id) seed = (seed * 31 + ch.codePointAt(0)!) % 97;
    gl.bindFramebuffer(gl.FRAMEBUFFER, f.fbo);
    gl.viewport(0, 0, w, h);
    this.gen.use().f4('uA', [seed, paper.fiber, 3.0, paper.flecks]);
    drawFullscreen(gl);
    f.paper = paper.id;
    return f;
  }

  /**
   * Paints a blank sheet `widthCM`×`heightCM` of `paper` with its guides, `longSide` pixels along
   * its longer side. `into` is painted over when it is of the size wanted, and let go otherwise.
   */
  paint(paper: PaperKind, guide: GuideConfig, widthCM: number, heightCM: number, longSide: number, into?: SheetPicture | null): SheetPicture {
    const gl = this.gl;
    // The paper is simulated small and its detail drawn at the size asked for.
    const simSide = Math.min(560, Math.max(64, longSide));
    const k = simSide / Math.max(widthCM, heightCM);
    const w = Math.max(8, Math.round(widthCM * k)), h = Math.max(8, Math.round(heightCM * k));
    const max = maxTextureSize(gl);
    const detail = Math.min(Math.max(1, longSide / simSide), max / Math.max(w, h));
    const W = Math.max(1, Math.round(w * detail)), H = Math.max(1, Math.round(h * detail));

    gl.disable(gl.SCISSOR_TEST);
    gl.disable(gl.BLEND);
    gl.bindVertexArray(this.vao);
    gl.activeTexture(gl.TEXTURE0);
    const fibre = this.fibres(paper, w, h);

    let out = into ?? null;
    if (out && (out.w !== W || out.h !== H)) {
      this.release(out);
      out = null;
    }
    if (!out) {
      const tex = gl.createTexture()!;
      gl.bindTexture(gl.TEXTURE_2D, tex);
      // Shown smaller than it is painted, more often than not.
      gl.texStorage2D(gl.TEXTURE_2D, Math.floor(Math.log2(Math.max(W, H))) + 1, gl.RGBA8, W, H);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      const fbo = gl.createFramebuffer()!;
      gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
      out = { tex, fbo, w: W, h: H };
    }

    const layout = guide.style === 'none' ? null : guideLayout(guide, w / k, h / k);
    const none = this.none;
    gl.bindFramebuffer(gl.FRAMEBUFFER, out.fbo);
    gl.viewport(0, 0, W, H);
    // As PaperRenderer.composite, for a sheet with nothing on it.
    this.compositeP
      .use()
      .f4('uRect', [0, 0, W, H])
      .f4('uTint', [paper.tint.r, paper.tint.g, paper.tint.b, paper.fiber])
      .f4('uGuide', [layout ? guideIndex(guide.style) : 0, layout?.rows ?? 1, layout?.cols ?? 1, 0])
      .f4('uGuideGrid', layout ? [layout.x, layout.y, layout.cellW, layout.cellH] : [0, 0, 1, 1])
      .f4('uGuideGap', layout ? [layout.gapW, layout.gapH, 0, 0] : [0, 0, 0, 0])
      .f4('uGuideColor', [paper.guide.r, paper.guide.g, paper.guide.b, paper.flecks > 0 ? 0.75 : 0.55])
      .f4('uHover', [0, 0, 0, 0])
      .f4('uMisc', [paper.flecks, 0, w / Math.max(h, 1), 1])
      .f1('uViewH', H)
      .f4('uGold', [0, w / k, h / k, 0])
      .tex('uWet', 0, none)
      .tex('uDry', 1, none)
      .tex('uPaperT', 2, fibre.tex)
      .tex('uFine', 3, none)
      .tex('uStroke', 4, none)
      .tex('uCopyT', 5, fibre.tex)
      .f4('uCopy', [0, 0, 1, 1])
      .f4('uCopy2', [1, 0, 0, 0])
      .f4('uFineBounds', [1, 1, -1, -1])
      .f4('uStrokeBounds', [1, 1, -1, -1])
      .tex('uDecorT', 6, fibre.tex)
      .f1('uDecorOn', 0);
    drawFullscreen(gl);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, out.tex);
    gl.generateMipmap(gl.TEXTURE_2D);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    return out;
  }

  release(p: SheetPicture) {
    this.gl.deleteTexture(p.tex);
    this.gl.deleteFramebuffer(p.fbo);
  }

  dispose() {
    const gl = this.gl;
    if (this.fibre) {
      gl.deleteTexture(this.fibre.tex);
      gl.deleteFramebuffer(this.fibre.fbo);
      this.fibre = null;
    }
    gl.deleteTexture(this.none);
    gl.deleteVertexArray(this.vao);
  }
}
