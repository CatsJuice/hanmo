// The desk the user has chosen, resolved for the current colour scheme (CurrentDesk in Swift).
import { AUTOMATIC_DESK, deskIsLight, findDesk, type DeskMaterial } from '@hanmo/core';
import type { Look } from './gfx/widgets';
import { host } from './host';

const KEY = 'hanmo.deskMaterial';
const listeners = new Set<() => void>();
const scheme = typeof matchMedia === 'function' ? matchMedia('(prefers-color-scheme: dark)') : null;
const notifyScheme = () => listeners.forEach((l) => l());
if (scheme) {
  if (typeof scheme.addEventListener === 'function') scheme.addEventListener('change', notifyScheme);
  else scheme.addListener?.(notifyScheme);
}

export function onPrefsChange(l: () => void) {
  listeners.add(l);
  return () => listeners.delete(l);
}

export function setDeskMaterial(id: string) {
  host.kv.set(KEY, id);
  listeners.forEach((l) => l());
}

export interface Desk {
  id: string;
  material: DeskMaterial;
  /** The system's dark appearance. */
  dark: boolean;
  isLight: boolean;
  look: Look;
}

export function currentDesk(): Desk {
  const id = host.kv.get(KEY) ?? AUTOMATIC_DESK;
  const dark = scheme?.matches ?? false;
  const material = findDesk(id, dark);
  const isLight = deskIsLight(material);
  return {
    id,
    material,
    dark,
    isLight,
    look: {
      night: !isLight,
      ink: isLight ? [0, 0, 0, 0.85] : [1, 1, 1, 0.92],
      deskInk: isLight ? [0.2, 0.169, 0.141, 1] : [0.949, 0.878, 0.749, 1],
      deskShadow: !isLight,
    },
  };
}
