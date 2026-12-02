// Port of apps/ios/Hanmo/Models/ArtworkStore.swift onto IndexedDB: work metadata, folders, and
// per-work blobs (gzip-compressed ink layers and a JPEG thumbnail).
import { newArtwork, type Artwork, type GuideConfig, type PaperSize, type WorkFolder } from '@hanmo/core';

const DB_NAME = 'hanmo';
const DB_VERSION = 1;

function request<T>(r: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
  });
}

function openDB(): Promise<IDBDatabase> {
  const r = indexedDB.open(DB_NAME, DB_VERSION);
  r.onupgradeneeded = () => {
    const db = r.result;
    db.createObjectStore('works', { keyPath: 'id' });
    db.createObjectStore('folders', { keyPath: 'id' });
    db.createObjectStore('blobs');
  };
  return request(r);
}

async function compress(data: ArrayBuffer | ArrayBufferView): Promise<Blob> {
  const stream = new Blob([data as BlobPart]).stream().pipeThrough(new CompressionStream('gzip'));
  return new Response(stream).blob();
}

async function decompress(blob: Blob): Promise<ArrayBuffer> {
  const stream = blob.stream().pipeThrough(new DecompressionStream('gzip'));
  return new Response(stream).arrayBuffer();
}

type Listener = () => void;

export class ArtworkStore {
  works: Artwork[] = [];
  folders: WorkFolder[] = [];
  /** Object URLs of thumbnails, by work id. */
  thumbnails = new Map<string, string>();
  ready: Promise<void>;
  private db!: IDBDatabase;
  private listeners = new Set<Listener>();
  private version = 0;

  constructor() {
    this.ready = this.load();
  }

  subscribe = (l: Listener) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };

  /** Changes whenever anything in the store does, for useSyncExternalStore. */
  getVersion = () => this.version;

  private emit() {
    this.version++;
    for (const l of this.listeners) l();
  }

  private sortWorks() {
    this.works.sort((a, b) => b.updatedAt - a.updatedAt);
  }

  private async load() {
    this.db = await openDB();
    const tx = this.db.transaction(['works', 'folders'], 'readonly');
    this.works = await request(tx.objectStore('works').getAll() as IDBRequest<Artwork[]>);
    this.folders = (await request(tx.objectStore('folders').getAll() as IDBRequest<WorkFolder[]>)).sort((a, b) => a.createdAt - b.createdAt);
    this.sortWorks();
    // A work whose folder is gone belongs on the top level.
    const known = new Set(this.folders.map((f) => f.id));
    for (const w of this.works) {
      if (w.folderID && !known.has(w.folderID)) {
        w.folderID = null;
        void this.put('works', w);
      }
    }
    await Promise.all(
      this.works.map(async (w) => {
        const blob = await this.getBlob(`${w.id}/thumb`);
        if (blob) this.thumbnails.set(w.id, URL.createObjectURL(blob));
      }),
    );
    this.emit();
  }

  private put(store: 'works' | 'folders', value: unknown) {
    return request(this.db.transaction(store, 'readwrite').objectStore(store).put(value));
  }

  private putBlob(key: string, blob: Blob) {
    return request(this.db.transaction('blobs', 'readwrite').objectStore('blobs').put(blob, key));
  }

  private async getBlob(key: string): Promise<Blob | undefined> {
    return request(this.db.transaction('blobs', 'readonly').objectStore('blobs').get(key) as IDBRequest<Blob | undefined>);
  }

  // MARK: Folders

  worksIn(folder: string | null) {
    return this.works.filter((w) => w.folderID === folder);
  }

  createFolder(name: string): WorkFolder {
    const folder = { id: crypto.randomUUID(), name, createdAt: Date.now() };
    this.folders.push(folder);
    void this.put('folders', folder);
    this.emit();
    return folder;
  }

  renameFolder(id: string, name: string) {
    const f = this.folders.find((x) => x.id === id);
    if (!f) return;
    f.name = name;
    void this.put('folders', f);
    this.emit();
  }

  /** Removes the folder only; what was in it goes back to the top level. */
  deleteFolder(id: string) {
    this.move(new Set(this.worksIn(id).map((w) => w.id)), null);
    this.folders = this.folders.filter((f) => f.id !== id);
    void request(this.db.transaction('folders', 'readwrite').objectStore('folders').delete(id));
    this.emit();
  }

  move(ids: Set<string>, folder: string | null) {
    for (const w of this.works) {
      if (ids.has(w.id) && w.folderID !== folder) {
        w.folderID = folder;
        void this.put('works', w);
      }
    }
    this.emit();
  }

  // MARK: Works

  create(title: string, paperID: string, size: PaperSize, guide: GuideConfig, folderID: string | null = null): Artwork {
    const work = { ...newArtwork(title, paperID, size, guide), folderID };
    this.works.unshift(work);
    void this.put('works', work);
    this.emit();
    return work;
  }

  /** A second copy of a work, ink and all, filed next to the original. */
  duplicate(work: Artwork): Artwork {
    const now = Date.now();
    const copy: Artwork = { ...structuredClone(work), id: crypto.randomUUID(), title: `${work.title} 副本`, createdAt: now, updatedAt: now };
    this.update(copy);
    // Everything the work has in storage goes along. The thumbnail gets its own URL, so that
    // deleting either work does not take the other's picture away.
    void (async () => {
      const thumb = this.thumbnails.get(work.id);
      if (thumb) {
        const blob = await fetch(thumb).then((r) => r.blob()).catch(() => null);
        if (blob) {
          this.thumbnails.set(copy.id, URL.createObjectURL(blob));
          this.emit();
        }
      }
      for (const k of ['ink', 'fine', 'thumb']) {
        const blob = await this.getBlob(`${work.id}/${k}`);
        if (blob) await this.putBlob(`${copy.id}/${k}`, blob);
      }
    })();
    return copy;
  }

  update(work: Artwork) {
    const copy = structuredClone(work);
    const i = this.works.findIndex((w) => w.id === work.id);
    if (i >= 0) this.works[i] = copy;
    else this.works.unshift(copy);
    this.sortWorks();
    void this.put('works', copy);
    this.emit();
  }

  delete(ids: Set<string>) {
    const tx = this.db.transaction(['works', 'blobs'], 'readwrite');
    for (const id of ids) {
      tx.objectStore('works').delete(id);
      for (const k of ['ink', 'fine', 'thumb']) tx.objectStore('blobs').delete(`${id}/${k}`);
      const url = this.thumbnails.get(id);
      if (url) URL.revokeObjectURL(url);
      this.thumbnails.delete(id);
    }
    this.works = this.works.filter((w) => !ids.has(w.id));
    this.emit();
  }

  /** Raw RGBA16F ink layer (absorbance) and the display-resolution detail layer. */
  async saveInk(work: Artwork, ink: Uint16Array, fine: ArrayBuffer | null, thumbnail: Blob | null) {
    this.update({ ...work, updatedAt: Date.now() });
    if (thumbnail) {
      const old = this.thumbnails.get(work.id);
      if (old) URL.revokeObjectURL(old);
      this.thumbnails.set(work.id, URL.createObjectURL(thumbnail));
      this.emit();
      await this.putBlob(`${work.id}/thumb`, thumbnail);
    }
    await this.putBlob(`${work.id}/ink`, await compress(ink));
    if (fine) await this.putBlob(`${work.id}/fine`, await compress(fine));
  }

  async loadInk(work: Artwork): Promise<Uint16Array | null> {
    const blob = await this.getBlob(`${work.id}/ink`);
    if (!blob) return null;
    const raw = new Uint16Array(await decompress(blob));
    return raw.length === work.inkWidth * work.inkHeight * 4 ? raw : null;
  }

  async loadFine(work: Artwork): Promise<ArrayBuffer | null> {
    const blob = await this.getBlob(`${work.id}/fine`);
    return blob ? decompress(blob) : null;
  }
}

export const store = new ArtworkStore();
