// 常用纸样 the visitor keeps, in this browser.
import { host } from '../host';
import { type SheetPreset, type SheetSpec } from '@hanmo/core';

const KEY = 'hanmo.sheetPresets';
let presets: SheetPreset[] | null = null;

export function userPresets(): SheetPreset[] {
  if (!presets) {
    try {
      const v = JSON.parse(host.kv.get(KEY) ?? '[]');
      presets = Array.isArray(v) ? v.filter((p) => p && typeof p.id === 'string' && p.spec) : [];
    } catch {
      presets = [];
    }
  }
  return presets;
}

function keep(next: SheetPreset[]) {
  presets = next;
  try {
    host.kv.set(KEY, JSON.stringify(next));
  } catch {
    // Full or blocked: kept for this visit only.
  }
}

export function savePreset(name: string, spec: SheetSpec) {
  keep([...userPresets(), { id: crypto.randomUUID(), name, spec: { ...spec, guide: { ...spec.guide } } }]);
}

export function renamePreset(id: string, name: string) {
  keep(userPresets().map((p) => (p.id === id ? { ...p, name } : p)));
}

export function deletePreset(id: string) {
  keep(userPresets().filter((p) => p.id !== id));
}
