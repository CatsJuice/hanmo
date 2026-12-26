// 小红书 小工具: an offline page in a container that keeps the page off the network. Works and
// settings go in the container's Storage, each work's files in its file system, the sample works
// come as scripts in the package, and a finished picture goes to the photo album.
// The contract is https://miniapp-sandbox.xiaohongshu.com/minitool/doc (§3); nothing here falls back
// to the browser's own storage, which the container does not keep.
import { gunzipSync, gzipSync } from 'fflate';
import type { DocStore, Host, Insets } from './types';
import { windowInsets, type WindowInfo } from './xhs-window';

type Options = Record<string, unknown>;
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Call = (options?: Options) => Promise<any>;
type MiniTool = Record<string, Call | undefined>;
interface LaunchOptions {
  miniToolEnv?: { buildVersion?: number | string; userDataPath?: string; windowInfo?: WindowInfo };
}
interface SampleFiles {
  strokes: string[];
  thumb: string[];
}

declare global {
  interface Window {
    xhs?: { miniTool?: MiniTool; launchOptions?: LaunchOptions };
    /** samples/manifest.js, and what samples/<slug>.js hands in. */
    HanmoSamples?: { index: string[]; ids: string[]; metas: Record<string, unknown>; files: Record<string, SampleFiles | undefined> };
  }
}

// MARK: The container

let mt: MiniTool | null = null;
/** The client's version as 9462 for 9.46.2, or null when it cannot be told. */
let client: number | null = null;
let root = '';

function readBuildVersion(launch: LaunchOptions | undefined): number | null {
  const value = launch?.miniToolEnv?.buildVersion;
  if (typeof value !== 'number' && typeof value !== 'string') return null;
  if (!/^[1-9]\d{6,}$/.test(String(value))) return null;
  const version = Number(value);
  // The last three digits number the build.
  return Number.isSafeInteger(version) ? Math.floor(version / 1000) : null;
}

/** The client is at least `min` and has every one of these methods. */
const can = (min: number, ...names: string[]) => client !== null && client >= min && !!mt && names.every((n) => typeof mt![n] === 'function');
const call = (name: string, options?: Options) => mt![name]!(options);

let told = false;
/** Says once that something will not be kept, in the container's own alert. */
function tell(message: string) {
  if (told) return;
  told = true;
  // Not in the middle of whatever is being drawn.
  setTimeout(() => alert(message), 300);
}

// MARK: Bytes

function bytesOf(blob: Blob): Promise<Uint8Array> {
  return new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(new Uint8Array(r.result as ArrayBuffer));
    r.onerror = () => reject(r.error);
    r.readAsArrayBuffer(blob);
  });
}

function dataURL(blob: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(r.result as string);
    r.onerror = () => reject(r.error);
    r.readAsDataURL(blob);
  });
}

function toBase64(bytes: Uint8Array): string {
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000) as unknown as number[]);
  return btoa(s);
}

function fromBase64(parts: string[]): Uint8Array {
  const decoded = parts.map((p) => atob(p));
  const out = new Uint8Array(decoded.reduce((n, d) => n + d.length, 0));
  let o = 0;
  for (const d of decoded) for (let i = 0; i < d.length; i++) out[o++] = d.charCodeAt(i);
  return out;
}

const view = (data: ArrayBuffer | ArrayBufferView) => (data instanceof ArrayBuffer ? new Uint8Array(data) : new Uint8Array(data.buffer, data.byteOffset, data.byteLength));

function image(src: string): Promise<HTMLImageElement> {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.onload = () => resolve(img);
    img.onerror = () => reject(new Error(`Could not load ${src}`));
    img.src = src;
  });
}

// MARK: Storage (§3.7): settings, works and folders, each a JSON string under one key

let storage = false;
/** Keys that could not be read: left alone, so what is there is not written over. */
const unread = new Set<string>();
const kv = new Map<string, string>();
const docs: Record<DocStore, Map<string, { id: string }>> = { works: new Map(), folders: new Map() };
/** The files in the file system, by key. */
const files = new Set<string>();

const contents: Record<string, () => unknown> = {
  'hanmo.kv': () => {
    const o: Record<string, string> = {};
    kv.forEach((v, k) => {
      // Without persistent file storage, sample flags must stay session-only so samples return next launch.
      if (!fs && (k === 'hanmo.samplesOffered' || k === 'hanmo.samplesAdded')) return;
      o[k] = v;
    });
    return o;
  },
  'hanmo.works': () => Array.from(docs.works.values()),
  'hanmo.folders': () => Array.from(docs.folders.values()),
  'hanmo.files': () => Array.from(files),
};

/** One write at a time, in the order asked. */
let writing: Promise<unknown> = Promise.resolve();
const waiting = new Map<string, Promise<void>>();

/** Writes `key` shortly, with whatever it holds by then. */
function keep(key: string): Promise<void> {
  if (!storage || unread.has(key)) return Promise.resolve();
  let p = waiting.get(key);
  if (!p) {
    p = new Promise<void>((resolve) => setTimeout(resolve, 30)).then(() => {
      waiting.delete(key);
      const run = writing.then(async () => {
        try {
          const result = await call('setStorage', { key, data: JSON.stringify(contents[key]()) });
          if (!result || result.errMsg !== 'setStorage:ok') throw new Error(result?.errMsg ?? 'not confirmed');
        } catch (e) {
          console.warn('Not saved', key, e);
          tell('保存没有成功，刚才的改动可能不会保留。请检查小红书的存储空间后重试。');
          throw e;
        }
      });
      writing = run.then(
        () => {},
        () => {},
      );
      return run;
    });
    waiting.set(key, p);
  }
  return p;
}

async function read<T>(key: string, known: string[], into: (value: T) => void) {
  // A key that was never written is not asked for: on Android that is a failure like any other.
  if (known.indexOf(key) < 0) return;
  try {
    const { data } = await call('getStorage', { key });
    if (data === null || data === undefined || data === '') return;
    into(JSON.parse(data) as T);
  } catch (e) {
    console.warn('Could not read', key, e);
    unread.add(key);
    tell('读取已保存的内容时出了问题，这次打开看到的可能不完整。请退出后重新打开。');
  }
}

// MARK: Files (§3.8): each work's ink, recording, thumbnail and copybook

let fs = false;
let writeChunk = 0;
let readChunk = 0;
/** Where files are kept when there is no file system: until the page is closed. */
const memory = new Map<string, Blob>();
let filing: Promise<unknown> = Promise.resolve();
/** Per-work deletion generation and tombstones so in-flight multi-file saves never resurrect deleted works. */
const workGen = new Map<string, number>();
const deletedWorks = new Set<string>();
const workIdOfKey = (key: string): string | null => {
  const slash = key.indexOf('/');
  return slash > 0 ? key.slice(0, slash) : null;
};
const isWorkStale = (id: string | null, gen: number) => id !== null && ((workGen.get(id) ?? 0) !== gen || deletedWorks.has(id));

const pathOf = (key: string) => `${root}/hanmo/${key.replace(/\//g, '.')}`;

function typeOf(key: string, bytes: Uint8Array) {
  if (/\/thumb$/.test(key)) return 'image/jpeg';
  if (/\/copybook$/.test(key)) return bytes[0] === 0x89 && bytes[1] === 0x50 ? 'image/png' : 'image/jpeg';
  return '';
}

async function writeFile(key: string, blob: Blob) {
  const bytes = await bytesOf(blob);
  const filePath = pathOf(key);
  // A chunk's base64 stays within the limit too.
  const step = writeChunk > 0 ? Math.max(3, Math.floor((writeChunk * 3) / 4 / 3) * 3) : bytes.length || 1;
  await call('writeFile', { filePath, data: toBase64(bytes.subarray(0, step)), encoding: 'base64' });
  for (let at = step; at < bytes.length; at += step) await call('appendFile', { filePath, data: toBase64(bytes.subarray(at, at + step)), encoding: 'base64' });
}

async function readFile(key: string): Promise<Blob> {
  const filePath = pathOf(key);
  const parts: Uint8Array[] = [];
  if (readChunk > 0) {
    // Keep chunk byte length a multiple of 3 so base64 chunks never split 24-bit groups.
    const length = Math.max(3, Math.floor((readChunk * 3) / 4 / 3) * 3);
    for (let position = 0; ; ) {
      const { data, bytesRead, eof } = await call('readFile', { filePath, encoding: 'base64', position, length });
      if (data) parts.push(fromBase64([data]));
      position += bytesRead;
      if (eof || !bytesRead) break;
    }
  } else {
    const { data } = await call('readFile', { filePath, encoding: 'base64' });
    parts.push(fromBase64([data ?? '']));
  }
  return new Blob(parts as BlobPart[], { type: typeOf(key, parts[0] ?? new Uint8Array(0)) });
}

// MARK: Samples: samples/manifest.js is loaded by the page, samples/<slug>.js when asked for

const loading = new Map<string, Promise<SampleFiles>>();

function sampleFiles(slug: string): Promise<SampleFiles> {
  let p = loading.get(slug);
  if (!p) {
    p = new Promise<SampleFiles>((resolve, reject) => {
      const s = document.createElement('script');
      s.src = `./samples/${slug}.js`;
      s.onload = () => {
        const f = window.HanmoSamples?.files[slug];
        if (f) resolve(f);
        else reject(new Error(`Sample ${slug} is empty`));
      };
      s.onerror = () => reject(new Error(`Sample ${slug} is missing`));
      document.head.appendChild(s);
      // Its text is not kept once it has been taken: a megabyte or so each.
      const drop = () =>
        setTimeout(() => {
          loading.delete(slug);
          if (window.HanmoSamples) delete window.HanmoSamples.files[slug];
          s.remove();
        }, 20000);
      s.addEventListener('load', drop);
      s.addEventListener('error', drop);
    });
    loading.set(slug, p);
  }
  return p;
}

// MARK: The window (§3.11): the status bar and the container's own buttons along the top

let insets: Insets = { top: 0, left: 0, right: 0, bottom: 0, blocks: [] };

/** The page's own safe area, as the WebView reports it, or as the platform's simulator sets it
 *  (in variables: a desktop browser has no `env()` of its own to give). */
function cssInsets() {
  const probe = document.createElement('div');
  probe.style.cssText =
    'position:fixed;left:0;top:0;width:0;height:0;visibility:hidden;padding:var(--safe-area-inset-top,env(safe-area-inset-top,0px)) var(--safe-area-inset-right,env(safe-area-inset-right,0px)) var(--safe-area-inset-bottom,env(safe-area-inset-bottom,0px)) var(--safe-area-inset-left,env(safe-area-inset-left,0px))';
  document.body.appendChild(probe);
  const s = getComputedStyle(probe);
  const v = { top: parseFloat(s.paddingTop) || 0, right: parseFloat(s.paddingRight) || 0, bottom: parseFloat(s.paddingBottom) || 0, left: parseFloat(s.paddingLeft) || 0 };
  probe.remove();
  return v;
}

function lookAtWindow(info: WindowInfo | undefined) {
  // What the container measured is the whole answer; the page's own safe area only stands in for it.
  const next = windowInsets(info, client) ?? { ...cssInsets(), blocks: [] };
  if (JSON.stringify(next) === JSON.stringify(insets)) return;
  insets = next;
  // The app lays everything out again on `resize`.
  dispatchEvent(new Event('resize'));
}

let asked = 0;
async function measureWindow() {
  if (!can(9490, 'getWindowInfo')) return lookAtWindow(undefined);
  const id = ++asked;
  try {
    const info = (await call('getWindowInfo')) as WindowInfo;
    // An answer from before the phone was turned or opened out says nothing about it now.
    if (id === asked) lookAtWindow(info);
  } catch {
    /* what was last measured stands */
  }
}

/** Turned round, folded or opened out: what was measured no longer holds. */
function watchWindow() {
  let W = innerWidth, H = innerHeight;
  addEventListener('resize', () => {
    if (innerWidth === W && innerHeight === H) return;
    W = innerWidth;
    H = innerHeight;
    asked++;
    lookAtWindow(undefined);
    void measureWindow();
  });
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden) void measureWindow();
  });
}

// MARK: Start

async function boot() {
  const xhs = window.xhs;
  mt = xhs?.miniTool ?? null;
  let launch = xhs?.launchOptions;
  client = readBuildVersion(launch);
  if ((client === null || !launch?.miniToolEnv?.userDataPath) && mt && typeof mt.getLaunchOptions === 'function') {
    try {
      const asked = (await call('getLaunchOptions')) as LaunchOptions;
      client = client ?? readBuildVersion(asked);
      launch = asked;
    } catch {
      console.warn('getLaunchOptions failed; the client version stays unknown');
    }
  }
  const env = launch?.miniToolEnv;
  lookAtWindow(env?.windowInfo);
  // The buttons may not have been laid out when the page was launched.
  void measureWindow();
  watchWindow();

  storage = can(9460, 'setStorage', 'getStorage', 'getStorageInfo');
  if (storage) {
    let known: string[] | null = null;
    try {
      known = ((await call('getStorageInfo')).keys as string[] | undefined) ?? [];
    } catch (e) {
      console.warn('Could not look at the storage', e);
    }
    if (known) {
      await Promise.all([
        read<Record<string, string>>('hanmo.kv', known, (o) => Object.keys(o).forEach((k) => kv.set(k, String(o[k])))),
        read<{ id: string }[]>('hanmo.works', known, (a) => a.forEach((w) => docs.works.set(w.id, w))),
        read<{ id: string }[]>('hanmo.folders', known, (a) => a.forEach((f) => docs.folders.set(f.id, f))),
        read<string[]>('hanmo.files', known, (a) => a.forEach((k) => files.add(k))),
      ]);
    } else {
      // Nothing can be told about what is there: nothing is written over it.
      Object.keys(contents).forEach((k) => unread.add(k));
      tell('读取已保存的内容时出了问题，这次打开看到的可能不完整。请退出后重新打开。');
    }
  }

  root = typeof env?.userDataPath === 'string' ? env.userDataPath : '';
  fs = storage && !!root && can(9490, 'writeFile', 'appendFile', 'readFile', 'unlink', 'mkdir', 'getFileStorageInfo');
  if (fs) {
    try {
      const info = await call('getFileStorageInfo');
      writeChunk = Number(info.writeChunkMaxBytes) || 0;
      readChunk = Number(info.readChunkMaxBytes) || 0;
    } catch {
      /* written and read whole */
    }
    try {
      await call('mkdir', { dirPath: `${root}/hanmo`, recursive: true });
    } catch {
      /* it is there already */
    }
  }
  if (!fs) {
    // Works without their files would open blank next time: they are not put on record either
    // (and what is on record is left as it is). Settings are still kept, where they can be.
    for (const k of ['hanmo.works', 'hanmo.folders', 'hanmo.files']) unread.add(k);
    kv.delete('hanmo.samplesOffered');
    kv.delete('hanmo.samplesAdded');
    docs.works.clear();
    docs.folders.clear();
    files.clear();
    workGen.clear();
    deletedWorks.clear();
    if (xhs) tell('这个版本的小红书还不能保存作品，这次写的字退出后不会保留。更新小红书后就可以保存了。');
    else console.warn('Not in the 小红书 container: nothing is kept after the page is closed.');
  }
}

const nativeGzip = typeof CompressionStream === 'function' && typeof DecompressionStream === 'function' && typeof Blob.prototype.stream === 'function';

export const host: Host = {
  ready: boot().catch((e) => console.warn('Could not start with the container', e)),

  kv: {
    get: (key) => (kv.has(key) ? kv.get(key)! : null),
    set(key, value) {
      kv.set(key, value);
      void keep('hanmo.kv').catch(() => {});
    },
  },

  db: {
    get ephemeral() {
      return !fs;
    },
    open: () => host.ready,
    all: <T,>(store: DocStore) => Promise.resolve(Array.from(docs[store].values()) as unknown as T[]),
    put(store, value) {
      if (store === 'works') deletedWorks.delete(value.id);
      docs[store].set(value.id, value);
      return keep(`hanmo.${store}`);
    },
    remove(store, id) {
      if (store === 'works') {
        workGen.set(id, (workGen.get(id) ?? 0) + 1);
        deletedWorks.add(id);
      }
      docs[store].delete(id);
      return keep(`hanmo.${store}`);
    },
    removeWorks(ids, keys) {
      for (const id of ids) {
        workGen.set(id, (workGen.get(id) ?? 0) + 1);
        deletedWorks.add(id);
        docs.works.delete(id);
      }
      const done = filing
        .catch(() => {})
        .then(async () => {
          for (const id of ids) {
            if (deletedWorks.has(id)) docs.works.delete(id);
          }
          if (!fs) {
            for (const k of keys) memory.delete(k);
            await keep('hanmo.works');
            return;
          }
          for (const key of keys) {
            const had = files.delete(key);
            try {
              await call('unlink', { filePath: pathOf(key) });
            } catch (e) {
              if (had) console.warn('Could not remove', key, e);
            }
          }
          await Promise.all([keep('hanmo.works'), keep('hanmo.files')]);
        });
      filing = done.then(
        () => {},
        () => {},
      );
      done.catch(() => {});
      return done;
    },
    saveWork(work, puts, deletes) {
      deletedWorks.delete(work.id);
      const gen = workGen.get(work.id) ?? 0;
      const done = filing
        .catch(() => {})
        .then(async () => {
          if (isWorkStale(work.id, gen)) return;
          if (!fs) {
            for (const [k, b] of puts) memory.set(k, b);
            for (const k of deletes) memory.delete(k);
            docs.works.set(work.id, work);
            await keep('hanmo.works');
            return;
          }
          const writtenKeys: string[] = [];
          for (const [key, blob] of puts) {
            if (isWorkStale(work.id, gen)) return;
            files.delete(key);
            try {
              await writeFile(key, blob);
            } catch (e) {
              void keep('hanmo.files').catch(() => {});
              tell('保存没有成功，刚才的改动可能不会保留。请检查小红书的存储空间后重试。');
              throw e;
            }
            if (isWorkStale(work.id, gen)) {
              try {
                await call('unlink', { filePath: pathOf(key) });
              } catch {
                /* cleaned up by removeWorks */
              }
              return;
            }
            files.add(key);
            writtenKeys.push(key);
          }
          for (const key of deletes) {
            if (isWorkStale(work.id, gen)) return;
            if (!files.has(key)) continue;
            files.delete(key);
            try {
              await call('unlink', { filePath: pathOf(key) });
            } catch (e) {
              console.warn('Could not remove', key, e);
            }
          }
          if (isWorkStale(work.id, gen)) {
            for (const key of writtenKeys) {
              files.delete(key);
              try {
                await call('unlink', { filePath: pathOf(key) });
              } catch {
                /* cleaned up by removeWorks */
              }
            }
            return;
          }
          docs.works.set(work.id, work);
          await Promise.all([keep('hanmo.files'), keep('hanmo.works')]);
        });
      filing = done.then(
        () => {},
        () => {},
      );
      return done;
    },
    async getBlob(key) {
      if (!fs) return memory.get(key);
      // Wait for any queued write/delete before inspecting `files` (which drops `key` mid-write).
      await filing.catch(() => {});
      if (!files.has(key)) return undefined;
      try {
        return await readFile(key);
      } catch (e) {
        console.warn('Could not read', key, e);
        return undefined;
      }
    },
    getBlobs(keys) {
      if (!fs) {
        const out = new Map<string, Blob>();
        for (const k of keys) {
          const b = memory.get(k);
          if (b) out.set(k, b);
        }
        return Promise.resolve(out);
      }
      const snap = filing
        .catch(() => {})
        .then(async () => {
          const out = new Map<string, Blob>();
          for (const key of keys) {
            if (!files.has(key)) continue;
            try {
              out.set(key, await readFile(key));
            } catch (e) {
              console.warn('Could not read', key, e);
            }
          }
          return out;
        });
      filing = snap.then(
        () => {},
        () => {},
      );
      return snap;
    },
    async hasBlob(key) {
      if (!fs) return memory.has(key);
      await filing.catch(() => {});
      return files.has(key);
    },
    putBlob(key, blob) {
      const wid = workIdOfKey(key);
      const gen = wid ? (workGen.get(wid) ?? 0) : 0;
      if (!fs) {
        if (!isWorkStale(wid, gen)) memory.set(key, blob);
        return Promise.resolve();
      }
      const done = filing
        .catch(() => {})
        .then(async () => {
          if (isWorkStale(wid, gen)) return;
          // Off the list while it is half written.
          files.delete(key);
          try {
            await writeFile(key, blob);
          } catch (e) {
            void keep('hanmo.files').catch(() => {});
            tell('保存没有成功，刚才的改动可能不会保留。请检查小红书的存储空间后重试。');
            throw e;
          }
          if (isWorkStale(wid, gen)) {
            try {
              await call('unlink', { filePath: pathOf(key) });
            } catch {
              /* cleaned up by removeWorks */
            }
            return;
          }
          files.add(key);
          await keep('hanmo.files');
        });
      filing = done.then(
        () => {},
        () => {},
      );
      return done;
    },
    deleteBlob: (key) => host.db.deleteBlobs([key]),
    deleteBlobs(keys) {
      if (!fs) {
        for (const k of keys) memory.delete(k);
        return Promise.resolve();
      }
      const done = filing
        .catch(() => {})
        .then(async () => {
          for (const key of keys) {
            if (!files.has(key)) continue;
            files.delete(key);
            try {
              await call('unlink', { filePath: pathOf(key) });
            } catch (e) {
              console.warn('Could not remove', key, e);
            }
          }
          await keep('hanmo.files');
        });
      filing = done.then(
        () => {},
        () => {},
      );
      return done;
    },
  },

  async gzip(data) {
    if (nativeGzip) {
      try {
        return await new Response(new Blob([data as BlobPart]).stream().pipeThrough(new CompressionStream('gzip'))).blob();
      } catch {
        /* the long way */
      }
    }
    return new Blob([gzipSync(view(data), { level: 1 }) as BlobPart]);
  },
  async gunzip(blob) {
    if (nativeGzip) {
      try {
        return await new Response(blob.stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
      } catch {
        /* the long way */
      }
    }
    const out = gunzipSync(await bytesOf(blob));
    return out.buffer.slice(out.byteOffset, out.byteOffset + out.byteLength) as ArrayBuffer;
  },

  asset: {
    json<T>(path: string) {
      const s = window.HanmoSamples;
      const meta = /^samples\/([^/]+)\/meta\.json$/.exec(path);
      const found = !s ? undefined : path === 'samples/index.json' ? s.index : path === 'samples/ids.json' ? s.ids : meta ? s.metas[meta[1]] : undefined;
      // A copy: the store keeps what it is given, and changes it.
      return found === undefined ? Promise.reject(new Error(`${path} is not in the package`)) : Promise.resolve(JSON.parse(JSON.stringify(found)) as T);
    },
    async blob(path) {
      const m = /^samples\/([^/]+)\/(strokes\.bin|thumb\.jpg)$/.exec(path);
      if (!m) throw new Error(`${path} is not in the package`);
      const f = await sampleFiles(m[1]);
      return m[2] === 'thumb.jpg' ? new Blob([fromBase64(f.thumb) as BlobPart], { type: 'image/jpeg' }) : new Blob([fromBase64(f.strokes) as BlobPart]);
    },
    bitmap: (path) =>
      image(`./${path}`)
        .then((img) => createImageBitmap(img))
        .catch(() => null),
  },

  bitmapFromURL: (url) => image(url).then((img) => createImageBitmap(img)),
  /** Drawn again from the picture: the page may not read an object URL back. */
  blobFromURL: (url) =>
    image(url)
      .then((img) => {
        const c = document.createElement('canvas');
        c.width = img.naturalWidth;
        c.height = img.naturalHeight;
        c.getContext('2d')!.drawImage(img, 0, 0);
        return new Promise<Blob | null>((resolve) => c.toBlob(resolve, 'image/jpeg', 0.9));
      })
      .catch(() => null),

  deliverLabel: '存到相册',
  /** To the photo album (§3.4, §3.21). */
  async deliver(blob) {
    const unified = can(9560, 'saveMediaToPhotosAlbum');
    if (!unified && !can(9420, 'saveImageToPhotosAlbum')) {
      alert('这个版本的小红书还不能把图片存到相册，请更新小红书后再试。');
      return;
    }
    try {
      const data = await dataURL(blob);
      let filePath = data;
      // A file rather than a long string, where the container can make one.
      if (typeof mt!.writeTempFile === 'function') {
        try {
          filePath = (await call('writeTempFile', { data })).filePath || data;
        } catch {
          /* handed over as it is */
        }
      }
      if (unified) {
        const { results } = await call('saveMediaToPhotosAlbum', { items: [{ type: 'image', filePath }] });
        const failed = (results as { errCode: number; errMsg: string }[] | undefined)?.find((r) => r.errCode !== 0);
        if (failed) throw failed;
      } else {
        await call('saveImageToPhotosAlbum', { filePath });
      }
      alert('已保存到相册');
    } catch (e) {
      console.warn('Picture not saved', e);
      alert('没有存成。请在系统设置里允许小红书访问相册后再试。');
    }
  },

  haptic() {
    if (can(9500, 'vibrateShort')) call('vibrateShort', { type: 'light' }).catch(() => {});
  },

  insets: () => insets,
};
