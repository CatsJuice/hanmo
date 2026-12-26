// Port of BrushState in apps/ios/Hanmo/Models/DeskSession.swift.
import { BRUSHES, GOLD_PIGMENT, type BrushKind, type Vec3 } from './models';

/** Live state of the brush in the hand. Mutated at input rate; deliberately not reactive. */
export class BrushState {
  kind: BrushKind = BRUSHES[1];
  /** 粗细倍率 */
  scale = 1;
  /** 含墨量 0…1。0.8 以上为饱墨（易涨墨），在砚边逼墨可降下来。 */
  load = 0;
  /** 压感灵敏度 0…1 */
  sensitivity = 0.35;
  /** 防抖强度 0…1 */
  stabilizer = 0.25;
  /** 笔上墨的色料强度（吸收率 × 浓度） */
  pigment: Vec3 = [2.4, 2.4, 2.4];
  /** 砚池里墨的色料强度 */
  poolPigment: Vec3 = [2.4, 2.4, 2.4];
  /** 笔上墨里的金（泥金），0 为没有 */
  metal = 0;
  /** 砚池里墨的金 */
  poolMetal = 0;
  /** 清水盂里已经洗进去的墨（吸收率）。换水归零。 */
  waterMurk: Vec3 = [0, 0, 0];

  get maxWidthCM() {
    return this.kind.widthCM * this.scale;
  }

  /** Colour of the ink currently on the brush. */
  get inkRGB(): Vec3 {
    return [Math.exp(-this.pigment[0]), Math.exp(-this.pigment[1]), Math.exp(-this.pigment[2])];
  }

  /** 0…1: how much the ink on the brush behaves like gold paste rather than like water. */
  get body() {
    return Math.min(1, this.metal / 0.35);
  }

  /** The dye in the ink besides its gold. Gold hides what little of another ink is left in it. */
  get dye(): Vec3 {
    const m = this.metal;
    if (m <= 0) return this.pigment;
    const show = (1 - Math.min(1, m)) ** 2;
    const at = (i: number) => Math.max(0, this.pigment[i] - GOLD_PIGMENT[i] * m) * show;
    return [at(0), at(1), at(2)];
  }

  /** 蘸墨：笔在砚池中停留，墨量上升并与池中墨色按量混合。 */
  dip(dt: number, press: number) {
    const step = Math.max(0, dt);
    const p = Math.max(0, Math.min(1, press));
    const added = Math.min(1 - this.load, step * (0.9 + 1.6 * p));
    if (!(added > 0)) {
      const k = Math.min(1, step * 1.5);
      for (let i = 0; i < 3; i++) this.pigment[i] += (this.poolPigment[i] - this.pigment[i]) * k;
      this.mixMetal(this.metal + (this.poolMetal - this.metal) * k);
      return;
    }
    const total = this.load + added;
    for (let i = 0; i < 3; i++) {
      this.pigment[i] = (this.pigment[i] * this.load + this.poolPigment[i] * added) / Math.max(total, 1e-4);
    }
    this.mixMetal((this.metal * this.load + this.poolMetal * added) / Math.max(total, 1e-4));
    this.load = total;
  }

  private mixMetal(v: number) {
    // The last trace goes, or a brush once dipped in gold would never be quite rid of it.
    this.metal = this.poolMetal === 0 && v < 0.02 ? 0 : v;
  }

  /** 逼墨：在砚边刮过 `distance`（以砚台直径为 1）。返回被刮下的墨量。 */
  scrape(distance: number, press: number): number {
    const floor = 0.45;
    if (this.load <= floor) return 0;
    const dist = Math.max(0, distance);
    const p = Math.max(0, Math.min(1, press));
    const removed = Math.min(this.load - floor, (this.load - floor) * dist * (0.9 + 1.6 * p));
    this.load -= removed;
    return removed;
  }

  /** 涮笔：搅动得越快洗得越快。返回是否还在出墨。 */
  rinse(dt: number, agitation: number): boolean {
    if (this.load <= 0.002) {
      this.load = 0;
      return false;
    }
    const step = Math.max(0, dt);
    const stir = Math.max(0, agitation);
    const removed = Math.min(this.load, step * (0.3 + 3.2 * stir) * Math.max(this.load, 0.25));
    this.load -= removed;
    for (let i = 0; i < 3; i++) this.waterMurk[i] = Math.min(this.waterMurk[i] + this.pigment[i] * removed * 0.4, 5);
    return true;
  }
}
