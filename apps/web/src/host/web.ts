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
  if (typeof indexedDB === 'undefined') return Promise.reject(new Error('IndexedDB unavailable'));
  const r = indexedDB.open(DB_NAME, DB_VERSION);
  r.onupgradeneeded = () => {
    const d = r.result;
    if (!d.objectStoreNames.contains('works')) d.createObjectStore('works', { keyPath: 'id' });
    if (!d.objectStoreNames.contains('folders')) d.createObjectStore('folders', { keyPath: 'id' });
    if (!d.objectStoreNames.contains('blobs')) d.createObjectStore('blobs');
  };
  return request(r).then((d) => {
    d.onclose = () => {
      if (db === d) db = null;
    };
    d.onversionchange = () => {
      d.close();
      if (db === d) db = null;
    };
    return d;
  });
}

let db: IDBDatabase | null = null;
let openingDB: Promise<IDBDatabase | null> | null = null;
let useMemoryDB = false;
const memDocs: Record<DocStore, Map<string, { id: string }>> = { works: new Map(), folders: new Map() };
const memBlobs = new Map<string, Blob>();
const memKV = new Map<string, string>();

async function ensureDB(): Promise<IDBDatabase | null> {
  if (useMemoryDB) return null;
  if (db) return db;
  if (!openingDB) {
    openingDB = openDB()
      .then((d) => {
        db = d;
        openingDB = null;
        return d;
      })
      .catch((e) => {
        console.warn('IndexedDB unavailable, falling back to memory store', e);
        useMemoryDB = true;
        openingDB = null;
        return null;
      });
  }
  return openingDB;
}

async function withDB<T>(run: (d: IDBDatabase) => Promise<T>, fallback: () => T | Promise<T>): Promise<T> {
  const d = await ensureDB();
  if (!d) return fallback();
  try {
    return await run(d);
  } catch (e) {
    if ((e as { name?: string } | null)?.name === 'InvalidStateError') {
      db = null;
      const reopened = await ensureDB();
      if (reopened) return run(reopened);
    }
    throw e;
  }
}

function txDone(tx: IDBTransaction): Promise<void> {
  return new Promise((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
    tx.onabort = () => reject(tx.error ?? new Error('Transaction aborted'));
  });
}

const NONE: Insets = { top: 0, left: 0, right: 0, bottom: 0, blocks: [] };

const at = (path: string) => new URL(path, document.baseURI);

export const host: Host = {
  ready: Promise.resolve(),

  kv: {
    get(key) {
      try {
        return localStorage.getItem(key) ?? (memKV.has(key) ? memKV.get(key)! : null);
      } catch {
        return memKV.has(key) ? memKV.get(key)! : null;
      }
    },
    set(key, value) {
      memKV.set(key, value);
      try {
        localStorage.setItem(key, value);
      } catch {
        /* storage blocked or full: kept in memory for this session */
      }
    },
  },

  db: {
    async open() {
      await ensureDB();
    },
    all<T>(store: DocStore) {
      return withDB(
        (d) => request(d.transaction(store, 'readonly').objectStore(store).getAll() as IDBRequest<T[]>),
        () => Array.from(memDocs[store].values()) as unknown as T[],
      );
    },
    put: (store, value) =>
      withDB<unknown>(
        (d) => request(d.transaction(store, 'readwrite').objectStore(store).put(value)),
        () => {
          memDocs[store].set(value.id, value);
        },
      ),
    remove: (store, id) =>
      withDB(
        (d) => request(d.transaction(store, 'readwrite').objectStore(store).delete(id)),
        () => {
          memDocs[store].delete(id);
        },
      ),
    removeWorks(ids, keys) {
      void withDB(
        (d) => {
          const tx = d.transaction(['works', 'blobs'], 'readwrite');
          for (const id of ids) tx.objectStore('works').delete(id);
          for (const k of keys) tx.objectStore('blobs').delete(k);
          return txDone(tx);
        },
        () => {
          for (const id of ids) memDocs.works.delete(id);
          for (const k of keys) memBlobs.delete(k);
        },
      );
    },
    saveWork(work, puts, deletes) {
      return withDB(
        (d) => {
          const tx = d.transaction(['works', 'blobs'], 'readwrite');
          const blobs = tx.objectStore('blobs');
          for (const [k, b] of puts) blobs.put(b, k);
          for (const k of deletes) blobs.delete(k);
          tx.objectStore('works').put(work);
          return txDone(tx);
        },
        () => {
          for (const [k, b] of puts) memBlobs.set(k, b);
          for (const k of deletes) memBlobs.delete(k);
          memDocs.works.set(work.id, work);
        },
      );
    },
    getBlob: (key) =>
      withDB(
        (d) => request(d.transaction('blobs', 'readonly').objectStore('blobs').get(key) as IDBRequest<Blob | undefined>),
        () => memBlobs.get(key),
      ),
    hasBlob: async (key) => !!(await host.db.getBlob(key)),
    putBlob: (key, blob) =>
      withDB<unknown>(
        (d) => request(d.transaction('blobs', 'readwrite').objectStore('blobs').put(blob, key)),
        () => {
          memBlobs.set(key, blob);
        },
      ),
    deleteBlob: (key) =>
      withDB(
        (d) => request(d.transaction('blobs', 'readwrite').objectStore('blobs').delete(key)),
        () => {
          memBlobs.delete(key);
        },
      ),
    deleteBlobs(keys) {
      return withDB(
        (d) => {
          const tx = d.transaction('blobs', 'readwrite');
          for (const k of keys) tx.objectStore('blobs').delete(k);
          return txDone(tx);
        },
        () => {
          for (const k of keys) memBlobs.delete(k);
        },
      );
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
    json: <T,>(path: string) =>
      fetch(at(path)).then((r) => {
        if (!r.ok) throw new Error(`HTTP ${r.status} for ${path}`);
        return r.json() as Promise<T>;
      }),
    blob: (path) =>
      fetch(at(path)).then((r) => {
        if (!r.ok) throw new Error(`HTTP ${r.status} for ${path}`);
        return r.blob();
      }),
    bitmap: (path) =>
      fetch(at(path))
        .then((r) => (r.ok ? r.blob() : null))
        .then((b) => (b ? createImageBitmap(b) : null)),
  },

  bitmapFromURL: (url) =>
    fetch(url)
      .then((r) => {
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        return r.blob();
      })
      .then((blob) => createImageBitmap(blob)),
  blobFromURL: (url) =>
    fetch(url)
      .then((r) => (r.ok ? r.blob() : null))
      .catch(() => null),

  deliverLabel: '分享',
  /** The system share sheet, or a download. */
  async deliver(blob, name, title) {
    const file = new File([blob], name, { type: 'image/png' });
    if (navigator.canShare?.({ files: [file] })) {
      try {
        await navigator.share({ files: [file], title });
        return;
      } catch (e) {
        if ((e as { name?: string } | null)?.name === 'AbortError') return;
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
