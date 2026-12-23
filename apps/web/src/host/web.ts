// The browser: IndexedDB for works and their files, localStorage for settings, and the site's
// own files fetched from beside the page.
import type { DocStore, Host, Insets } from './types';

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

let db!: IDBDatabase;

const NONE: Insets = { top: 0, left: 0, right: 0, bottom: 0, blocks: [] };

const at = (path: string) => new URL(path, document.baseURI);

export const host: Host = {
  ready: Promise.resolve(),

  kv: {
    get: (key) => localStorage.getItem(key),
    set: (key, value) => localStorage.setItem(key, value),
  },

  db: {
    async open() {
      db = await openDB();
    },
    all<T>(store: DocStore) {
      return request(db.transaction(store, 'readonly').objectStore(store).getAll() as IDBRequest<T[]>);
    },
    put: (store, value) => request(db.transaction(store, 'readwrite').objectStore(store).put(value)),
    remove: (store, id) => request(db.transaction(store, 'readwrite').objectStore(store).delete(id)),
    removeWorks(ids, keys) {
      const tx = db.transaction(['works', 'blobs'], 'readwrite');
      for (const id of ids) tx.objectStore('works').delete(id);
      for (const k of keys) tx.objectStore('blobs').delete(k);
    },
    getBlob: (key) => request(db.transaction('blobs', 'readonly').objectStore('blobs').get(key) as IDBRequest<Blob | undefined>),
    hasBlob: async (key) => !!(await host.db.getBlob(key)),
    putBlob: (key, blob) => request(db.transaction('blobs', 'readwrite').objectStore('blobs').put(blob, key)),
    deleteBlob: (key) => request(db.transaction('blobs', 'readwrite').objectStore('blobs').delete(key)),
    deleteBlobs(keys) {
      const tx = db.transaction('blobs', 'readwrite');
      for (const k of keys) tx.objectStore('blobs').delete(k);
      return new Promise<void>((resolve, reject) => {
        tx.oncomplete = () => resolve();
        tx.onerror = () => reject(tx.error);
      });
    },
  },

  gzip(data) {
    const stream = new Blob([data as BlobPart]).stream().pipeThrough(new CompressionStream('gzip'));
    return new Response(stream).blob();
  },
  gunzip(blob) {
    const stream = blob.stream().pipeThrough(new DecompressionStream('gzip'));
    return new Response(stream).arrayBuffer();
  },

  asset: {
    json: <T,>(path: string) => fetch(at(path)).then((r) => r.json()) as Promise<T>,
    blob: (path) => fetch(at(path)).then((r) => r.blob()),
    bitmap: (path) =>
      fetch(at(path))
        .then((r) => (r.ok ? r.blob() : null))
        .then((b) => (b ? createImageBitmap(b) : null)),
  },

  bitmapFromURL: (url) =>
    fetch(url)
      .then((r) => r.blob())
      .then((blob) => createImageBitmap(blob)),
  blobFromURL: (url) =>
    fetch(url)
      .then((r) => r.blob())
      .catch(() => null),

  deliverLabel: '分享',
  /** The system share sheet, or a download. */
  async deliver(blob, name, title) {
    const file = new File([blob], name, { type: 'image/png' });
    if (navigator.canShare?.({ files: [file] })) {
      try {
        await navigator.share({ files: [file], title });
        return;
      } catch {
        /* fall through to a download */
      }
    }
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = name;
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  },

  haptic() {
    navigator.vibrate?.(10);
  },

  insets: () => NONE,
};
