// Port of apps/ios/Hanmo/Desk/DeskMaterial.swift.
import { rgb, type RGB } from './models';

export interface DeskMaterial {
  id: string;
  name: string;
  /** 0 timber, 1 bamboo, 2 stone, 3 flat colour, 4 concrete */
  kind: number;
  dark: RGB;
  light: RGB;
  plank: number;
  rings: number;
  sheen: number;
  knots: number;
}

const m = (id: string, name: string, kind: number, dark: RGB, light: RGB, o: Partial<DeskMaterial> = {}): DeskMaterial => ({
  id, name, kind, dark, light, plank: 200, rings: 5.5, sheen: 0.5, knots: 0.12, ...o,
});

export const AUTOMATIC_DESK = 'auto';

const automaticDark = m(AUTOMATIC_DESK, '默认', 3, rgb(0.105, 0.107, 0.112), rgb(0.125, 0.127, 0.132), { sheen: 0.3 });

export const DESK_MATERIALS: DeskMaterial[] = [
  m(AUTOMATIC_DESK, '默认', 3, rgb(0.93, 0.93, 0.92), rgb(0.955, 0.955, 0.95), { sheen: 0.04 }),
  m('white', '纯白', 3, rgb(0.93, 0.93, 0.92), rgb(0.955, 0.955, 0.95), { sheen: 0.04 }),
  m('mist', '雾灰', 3, rgb(0.74, 0.745, 0.75), rgb(0.78, 0.785, 0.79), { sheen: 0.06 }),
  m('black', '哑光黑', 3, rgb(0.085, 0.087, 0.092), rgb(0.105, 0.107, 0.112), { sheen: 0.35 }),
  m('maple', '浅枫木', 0, rgb(0.74, 0.62, 0.46), rgb(0.89, 0.8, 0.65), { plank: 4000, rings: 3.2, sheen: 0.12, knots: 0 }),
  m('concrete', '水泥', 4, rgb(0.29, 0.29, 0.285), rgb(0.45, 0.45, 0.44), { sheen: 0.12 }),
  m('walnut', '胡桃木', 0, rgb(0.15, 0.088, 0.055), rgb(0.345, 0.215, 0.13)),
  m('rosewood', '紫檀', 0, rgb(0.115, 0.038, 0.034), rgb(0.335, 0.115, 0.08), { plank: 4000, rings: 9, sheen: 0.8, knots: 0 }),
  m('elm', '老榆木', 0, rgb(0.3, 0.205, 0.12), rgb(0.56, 0.42, 0.27), { plank: 250, rings: 3.6, sheen: 0.3, knots: 0.3 }),
  m('ebony', '乌木', 0, rgb(0.036, 0.032, 0.03), rgb(0.135, 0.115, 0.1), { plank: 320, rings: 7.5, sheen: 0.9, knots: 0.04 }),
  m('bamboo', '碳化竹', 1, rgb(0.27, 0.17, 0.085), rgb(0.52, 0.375, 0.2), { sheen: 0.45 }),
  m('slate', '青石', 2, rgb(0.105, 0.125, 0.135), rgb(0.265, 0.295, 0.305), { sheen: 0.3 }),
];

export function findDesk(id: string, dark: boolean): DeskMaterial {
  if (id === AUTOMATIC_DESK && dark) return automaticDark;
  return DESK_MATERIALS.find((d) => d.id === id) ?? DESK_MATERIALS[0];
}

/** Pale tops need dark lettering. */
export function deskIsLight(d: DeskMaterial): boolean {
  return (d.dark.r + d.dark.g + d.dark.b + d.light.r + d.light.g + d.light.b) / 6 > 0.56;
}
