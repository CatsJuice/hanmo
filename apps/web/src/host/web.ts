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

async function openDB(): Promise<IDBDatabase> {
  if (typeof indexedDB === 'undefined' || !indexedDB) throw new Error('IndexedDB unavailable');
  const r = indexedDB.open(DB_NAME, DB_VERSION);
  r.onupgradeneeded = () => {
    const d = r.result;
    if (!d.objectStoreNames.contains('works')) d.createObjectStore('works', { keyPath: 'id' });
    if (!d.objectStoreNames.contains('folders')) d.createObjectStore('folders', { keyPath: 'id' });
    if (!d.objectStoreNames.contains('blobs')) d.createObjectStore('blobs');
  };
  const d = await request(r);
  d.onclose = () => {
    if (db === d) db = null;
  };
  d.onversionchange = () => {
    d.close();
    if (db === d) db = null;
  };
  return d;
}

let db: IDBDatabase | null = null;
let openingDB: Promise<IDBDatabase | null> | null = null;
let useMemoryDB = false;
let warnedEphemeral = false;
const memDocs: Record<DocStore, Map<string, { id: string }>> = { works: new Map(), folders: new Map() };
const memBlobs = new Map<string, Blob>();
const memKV = new Map<string, string>();
/** Keys tied to the persisted work library: must live in memory whenever works live in memory. */
const LIBRARY_SCOPED_KV = new Set(['hanmo.samplesOffered', 'hanmo.samplesAdded', 'hanmo.galleryHint']);

function showEphemeralNotice() {
  if (warnedEphemeral) return;
  warnedEphemeral = true;
  if (typeof document === 'undefined') return;
  document.documentElement?.setAttribute('data-ephemeral-storage', 'true');
  if (typeof dispatchEvent === 'function' && typeof CustomEvent === 'function') {
    dispatchEvent(new CustomEvent('hanmo:ephemeral-storage'));
  }
  const mount = () => {
    if (!document.body || document.getElementById('hanmo-ephemeral-banner')) return;
    const bar = document.createElement('div');
    bar.id = 'hanmo-ephemeral-banner';
    bar.setAttribute('role', 'status');
    bar.setAttribute('aria-live', 'polite');
    bar.style.cssText = [
      'position:fixed',
      'left:50%',
      'bottom:16px',
      'transform:translateX(-50%)',
      'z-index:2147483646',
      'max-width:min(92vw,560px)',
      'padding:10px 14px',
      'border-radius:14px',
      'background:rgba(28,24,21,0.9)',
      'backdrop-filter:blur(14px)',
      '-webkit-backdrop-filter:blur(14px)',
      'color:rgba(255,250,242,0.95)',
      'box-shadow:0 8px 28px rgba(0,0,0,0.28),0 0 0 1px rgba(255,255,255,0.12)',
      'font:500 13px/1.45 -apple-system,BlinkMacSystemFont,"PingFang SC","Songti SC",sans-serif',
      'display:flex',
      'align-items:center',
      'gap:10px',
      'pointer-events:auto',
    ].join(';');

    const msg = document.createElement('span');
    msg.textContent = '当前浏览器存储不可用（如无痕或受限环境），刷新或关闭页面后作品会丢失；写完请点「分享」导出图片保存。';
    msg.style.cssText = 'flex:1;min-width:0;';

    const exportBtn = document.createElement('button');
    exportBtn.type = 'button';
    exportBtn.textContent = '导出图片';
    exportBtn.style.cssText = [
      'flex:none',
      'border:0',
      'border-radius:999px',
      'padding:5px 11px',
      'background:rgba(255,255,255,0.18)',
      'color:#fff',
      'font:600 12px/1.2 inherit',
      'cursor:pointer',
    ].join(';');
    exportBtn.onclick = () => {
      if (typeof dispatchEvent === 'function' && typeof CustomEvent === 'function') {
        dispatchEvent(new CustomEvent('hanmo:open-share'));
      }
    };

    const closeBtn = document.createElement('button');
    closeBtn.type = 'button';
    closeBtn.setAttribute('aria-label', '关闭提示');
    closeBtn.textContent = '知道了';
    closeBtn.style.cssText = [
      'flex:none',
      'border:0',
      'border-radius:999px',
      'padding:5px 10px',
      'background:transparent',
      'color:rgba(255,250,242,0.72)',
      'font:500 12px/1.2 inherit',
      'cursor:pointer',
    ].join(';');
    closeBtn.onclick = () => bar.remove();

    bar.appendChild(msg);
    bar.appendChild(exportBtn);
    bar.appendChild(closeBtn);
    document.body.appendChild(bar);
  };

  const isEmbed = typeof location !== 'undefined' && new URLSearchParams(location.search).has('embed') && typeof window !== 'undefined' && window.parent !== window;
  const scheduleMount = () => {
    if (document.body) mount();
    else document.addEventListener('DOMContentLoaded', mount, { once: true });
  };
  if (isEmbed) {
    document.addEventListener('pointerdown', scheduleMount, { once: true, capture: true });
  } else {
    scheduleMount();
  }
}

async function ensureDB(): Promise<IDBDatabase | null> {
  if (useMemoryDB) return null;
  if (db) return db;
  if (!openingDB) {
    openingDB = Promise.resolve()
      .then(() => openDB())
      .then((d) => {
        db = d;
        openingDB = null;
        return d;
      })
      .catch((e) => {
        console.warn('IndexedDB unavailable, falling back to memory store', e);
        useMemoryDB = true;
        openingDB = null;
        showEphemeralNotice();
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
      if (useMemoryDB && LIBRARY_SCOPED_KV.has(key)) {
        return memKV.has(key) ? memKV.get(key)! : null;
      }
      try {
        return localStorage.getItem(key) ?? (memKV.has(key) ? memKV.get(key)! : null);
      } catch {
        return memKV.has(key) ? memKV.get(key)! : null;
      }
    },
    set(key, value) {
      memKV.set(key, value);
      if (useMemoryDB && LIBRARY_SCOPED_KV.has(key)) return;
      try {
        localStorage.setItem(key, value);
      } catch {
        /* storage blocked or full: kept in memory for this session */
      }
    },
  },

  db: {
    get ephemeral() {
      return useMemoryDB;
    },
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
      const done = withDB(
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
      done.catch(() => {});
      return done;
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
    getBlobs(keys) {
      if (useMemoryDB) {
        const out = new Map<string, Blob>();
        for (const k of keys) {
          const b = memBlobs.get(k);
          if (b) out.set(k, b);
        }
        return Promise.resolve(out);
      }
      const runSnapshot = (d: IDBDatabase) => {
        const tx = d.transaction('blobs', 'readonly');
        const store = tx.objectStore('blobs');
        const out = new Map<string, Blob>();
        for (const k of keys) {
          const req = store.get(k) as IDBRequest<Blob | undefined>;
          req.onsuccess = () => {
            if (req.result !== undefined) out.set(k, req.result);
          };
        }
        return txDone(tx).then(() => out);
      };
      if (db) {
        try {
          return runSnapshot(db);
        } catch (e) {
          if ((e as { name?: string } | null)?.name === 'InvalidStateError') db = null;
          else return Promise.reject(e);
        }
      }
      return withDB(runSnapshot, () => {
        const out = new Map<string, Blob>();
        for (const k of keys) {
          const b = memBlobs.get(k);
          if (b) out.set(k, b);
        }
        return out;
      });
    },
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
