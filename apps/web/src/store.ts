// Port of apps/ios/Hanmo/Models/ArtworkStore.swift onto IndexedDB: work metadata, folders, and
// per-work blobs (gzip-compressed ink layers and recording, and a JPEG thumbnail).
import { decodeRecording, encodeRecording, isReplayable, newArtwork, type Artwork, type GuideConfig, type InkRecording, type PaperSize, type WorkFolder } from '@hanmo/core';
import { firstEngaged } from './embed';
import { rebuildInk } from './rebuild';

/** Everything a work keeps in the blob store, by key suffix. */
const BLOBS = ['ink', 'fine', 'strokes', 'thumb', 'copybook'];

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
  /** Resolves once the works' metadata has been read: enough to lay the gallery out. The
   *  thumbnails (and, the first time, the sample works' files) come in after it. */
  ready: Promise<void>;
  /** The metadata has been read (see `ready`). Until then the gallery shows a skeleton. */
  loaded = false;
  /** Works whose files are still on their way (the samples, the first time): they are laid out
   *  from their metadata, but cannot be opened, moved or changed until everything is in. */
  incoming = new Set<string>();
  /** Works whose ink is still being written from their recording, with how far along (0…1).
   *  They cannot be opened until it is done. */
  preparing = new Map<string, number>();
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
    const samples = await this.sampleMetas();
    this.sortWorks();
    // A work whose folder is gone belongs on the top level.
    const known = new Set(this.folders.map((f) => f.id));
    for (const w of this.works) {
      if (w.folderID && !known.has(w.folderID)) {
        w.folderID = null;
        void this.put('works', w);
      }
    }
    // Laid out at once from their sizes; the pictures follow.
    this.loaded = true;
    this.emit();
    void this.fill(samples);
  }

  /** Everything that is not needed to lay the gallery out: thumbnails, then the samples' files,
   *  then (once the visitor uses the app) their ink. */
  private async fill(samples: { dir: URL; meta: Artwork }[]) {
    const own = this.works.filter((w) => !this.incoming.has(w.id));
    await Promise.all(
      own.map(async (w) => {
        const blob = await this.getBlob(`${w.id}/thumb`);
        if (blob) this.thumbnails.set(w.id, URL.createObjectURL(blob));
      }),
    );
    this.emit();
    if (samples.length) await this.addSamples(samples);
    // On the home page, writing the samples' ink waits until the visitor uses the app, so it does
    // not take the page's main thread while it is being read.
    void firstEngaged.then(() => this.prepareInk());
  }

  // MARK: Samples

  /**
   * The first time the library opens, the sample works go into it. Their metadata is read first
   * (all at once) so they can be laid out straight away; their recording and thumbnail follow in
   * `addSamples`, and their ink is written from the recording afterwards (see `prepareInk`).
   */
  private async sampleMetas(): Promise<{ dir: URL; meta: Artwork }[]> {
    if (localStorage.getItem('hanmo.samplesAdded')) return [];
    try {
      const base = new URL('samples/', document.baseURI);
      const slugs = (await fetch(new URL('index.json', base)).then((r) => r.json())) as string[];
      const known = new Set(this.works.map((w) => w.id));
      const metas = await Promise.all(
        slugs.map(async (slug) => {
          const dir = new URL(`${slug}/`, base);
          return { dir, meta: (await fetch(new URL('meta.json', dir)).then((r) => r.json())) as Artwork };
        }),
      );
      const fresh = metas.filter((m) => !known.has(m.meta.id));
      // In the library for now, but not stored until their files are (see `addSamples`).
      for (const { meta } of fresh) {
        this.works.push(meta);
        this.incoming.add(meta.id);
      }
      if (!fresh.length) localStorage.setItem('hanmo.samplesAdded', '1');
      return fresh;
    } catch (e) {
      // Offline or the files are missing: try again next time.
      console.warn('Sample works not added', e);
      return [];
    }
  }

  private async addSamples(samples: { dir: URL; meta: Artwork }[]) {
    let failed = false;
    await Promise.all(
      samples.map(async ({ dir, meta }) => {
        try {
          const [strokes, thumb] = await Promise.all([fetch(new URL('strokes.bin', dir)).then((r) => r.blob()), fetch(new URL('thumb.jpg', dir)).then((r) => r.blob())]);
          await this.putBlob(`${meta.id}/strokes`, strokes);
          await this.putBlob(`${meta.id}/thumb`, thumb);
          // The work last: once it is on record, it is never fetched again.
          await this.put('works', meta);
          this.thumbnails.set(meta.id, URL.createObjectURL(thumb));
        } catch (e) {
          failed = true;
          console.warn('Sample work not added', meta.title, e);
          this.works = this.works.filter((w) => w.id !== meta.id);
        }
        this.incoming.delete(meta.id);
        this.emit();
      }),
    );
    if (!failed) localStorage.setItem('hanmo.samplesAdded', '1');
  }

  /** Writes the ink of every work that has a playable recording but no ink yet, one at a time. */
  private async prepareInk() {
    const todo: Artwork[] = [];
    for (const w of this.works) {
      if (await this.getBlob(`${w.id}/ink`)) continue;
      const recording = await this.loadRecording(w);
      if (isReplayable(recording)) todo.push(w);
    }
    if (!todo.length) return;
    for (const w of todo) this.preparing.set(w.id, 0);
    this.emit();
    for (const w of todo) {
      try {
        await this.rebuild(w);
      } catch (e) {
        console.warn('Could not write the ink of', w.title, e);
      }
      this.preparing.delete(w.id);
      this.emit();
    }
  }

  private async rebuild(work: Artwork) {
    const recording = await this.loadRecording(work);
    if (!recording) return;
    let shown = 0;
    const gone = () => !this.works.some((w) => w.id === work.id);
    const result = await rebuildInk(
      work,
      recording,
      (p) => {
        // Redraw the ring only when it has moved visibly.
        if (p - shown < 0.01 && p < 1) return;
        shown = p;
        this.preparing.set(work.id, p);
        this.emit();
      },
      gone,
    );
    if (!result || gone()) return;
    // The fine layer first: the ink is what says the work is ready.
    await this.putBlob(`${work.id}/fine`, await compress(result.fine));
    await this.putBlob(`${work.id}/ink`, await compress(result.ink));
    // Its size goes on record without touching its dates, so it keeps its place in the library.
    const current = this.works.find((w) => w.id === work.id);
    if (current) {
      current.inkWidth = result.width;
      current.inkHeight = result.height;
      await this.put('works', current);
    }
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
      for (const k of BLOBS) {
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
      for (const k of BLOBS) tx.objectStore('blobs').delete(`${id}/${k}`);
      const url = this.thumbnails.get(id);
      if (url) URL.revokeObjectURL(url);
      this.thumbnails.delete(id);
    }
    this.works = this.works.filter((w) => !ids.has(w.id));
    this.emit();
  }

  /** Raw RGBA16F ink layer (absorbance) and the display-resolution detail layer.
   *  `recording` is how the ink was written; null removes any older one. */
  async saveInk(work: Artwork, ink: Uint16Array, fine: ArrayBuffer | null, recording: InkRecording | null, thumbnail: Blob | null) {
    this.update({ ...work, updatedAt: Date.now(), replayable: isReplayable(recording) });
    if (thumbnail) {
      const old = this.thumbnails.get(work.id);
      if (old) URL.revokeObjectURL(old);
      this.thumbnails.set(work.id, URL.createObjectURL(thumbnail));
      this.emit();
      await this.putBlob(`${work.id}/thumb`, thumbnail);
    }
    if (recording) await this.putBlob(`${work.id}/strokes`, await compress(new TextEncoder().encode(encodeRecording(recording))));
    else await request(this.db.transaction('blobs', 'readwrite').objectStore('blobs').delete(`${work.id}/strokes`));
    await this.putBlob(`${work.id}/ink`, await compress(ink));
    if (fine) await this.putBlob(`${work.id}/fine`, await compress(fine));
  }

  /** How the work's ink was written, if that was recorded. */
  async loadRecording(work: Artwork): Promise<InkRecording | null> {
    const blob = await this.getBlob(`${work.id}/strokes`);
    if (!blob) return null;
    try {
      return decodeRecording(new TextDecoder().decode(await decompress(blob)));
    } catch {
      return null;
    }
  }

  /** 字帖: the picture a work is written over, kept as the image file it is; null takes it away. */
  async saveCopybook(work: Artwork, picture: Blob | null) {
    if (picture) await this.putBlob(`${work.id}/copybook`, picture);
    else await request(this.db.transaction('blobs', 'readwrite').objectStore('blobs').delete(`${work.id}/copybook`));
  }

  async loadCopybook(work: Artwork): Promise<Blob | null> {
    return (await this.getBlob(`${work.id}/copybook`)) ?? null;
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
