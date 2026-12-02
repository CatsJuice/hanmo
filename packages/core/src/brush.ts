// Port of BrushState in apps/ios/Hanmo/Models/DeskSession.swift.
import { BRUSHES, type BrushKind, type Vec3 } from './models';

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
  /** 清水盂里已经洗进去的墨（吸收率）。换水归零。 */
  waterMurk: Vec3 = [0, 0, 0];

  get maxWidthCM() {
    return this.kind.widthCM * this.scale;
  }

  /** Colour of the ink currently on the brush. */
  get inkRGB(): Vec3 {
    return [Math.exp(-this.pigment[0]), Math.exp(-this.pigment[1]), Math.exp(-this.pigment[2])];
  }

  /** 蘸墨：笔在砚池中停留，墨量上升并与池中墨色按量混合。 */
  dip(dt: number, press: number) {
    const added = Math.min(1 - this.load, dt * (0.9 + 1.6 * press));
    if (!(added > 0)) {
      const k = Math.min(1, dt * 1.5);
      for (let i = 0; i < 3; i++) this.pigment[i] += (this.poolPigment[i] - this.pigment[i]) * k;
      return;
    }
    const total = this.load + added;
    for (let i = 0; i < 3; i++) {
      this.pigment[i] = (this.pigment[i] * this.load + this.poolPigment[i] * added) / Math.max(total, 1e-4);
    }
    this.load = total;
  }

  /** 逼墨：在砚边刮过 `distance`（以砚台直径为 1）。返回被刮下的墨量。 */
  scrape(distance: number, press: number): number {
    const floor = 0.45;
    if (this.load <= floor) return 0;
    const removed = Math.min(this.load - floor, (this.load - floor) * distance * (0.9 + 1.6 * press));
    this.load -= removed;
    return removed;
  }

  /** 涮笔：搅动得越快洗得越快。返回是否还在出墨。 */
  rinse(dt: number, agitation: number): boolean {
    if (this.load <= 0.002) {
      this.load = 0;
      return false;
    }
    const removed = Math.min(this.load, dt * (0.3 + 3.2 * agitation) * Math.max(this.load, 0.25));
    this.load -= removed;
    for (let i = 0; i < 3; i++) this.waterMurk[i] = Math.min(this.waterMurk[i] + this.pigment[i] * removed * 0.4, 5);
    return true;
  }
}
