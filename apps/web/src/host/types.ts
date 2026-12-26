// What the app asks of the place it runs in: somewhere to keep things, the files it ships with,
// and a way to hand a finished picture on. The browser's own (web.ts) is what `./host` resolves
// to; the 小红书 小工具 build swaps in xhs.ts (see vite.xhs.config.ts).

export type DocStore = 'works' | 'folders';

export interface Insets {
  top: number;
  left: number;
  right: number;
  bottom: number;
  blocks: { x: number; y: number; w: number; h: number }[];
}

export interface Host {
  /** Resolves once `kv` can be read. Nothing reads it before. */
  ready: Promise<void>;

  /** Small settings kept between visits, read and written at once. */
  kv: {
    get(key: string): string | null;
    set(key: string, value: string): void;
  };

  /** Works, folders, and each work's files. */
  db: {
    /** True when persistent storage failed or is unavailable and works live only in memory for this session. */
    readonly ephemeral?: boolean;
    open(): Promise<void>;
    all<T>(store: DocStore): Promise<T[]>;
    put(store: DocStore, value: { id: string }): Promise<unknown>;
    remove(store: DocStore, id: string): Promise<unknown>;
    /** Takes works off the record together with their files (`keys`). */
    removeWorks(ids: string[], keys: string[]): void | Promise<void>;
    /** Atomically writes a work record alongside its updated/deleted blobs when supported. */
    saveWork?(work: { id: string }, puts: [string, Blob][], deletes: string[]): Promise<void>;
    getBlob(key: string): Promise<Blob | undefined>;
    /** Reads a consistent snapshot of multiple blobs in one transaction/turn when supported. */
    getBlobs?(keys: string[]): Promise<Map<string, Blob>>;
    hasBlob(key: string): Promise<boolean>;
    putBlob(key: string, blob: Blob): Promise<unknown>;
    deleteBlob(key: string): Promise<unknown>;
    /** All of them gone before it resolves. */
    deleteBlobs(keys: string[]): Promise<void>;
  };

  gzip(data: ArrayBuffer | ArrayBufferView): Promise<Blob>;
  gunzip(blob: Blob): Promise<ArrayBuffer>;

  /** The files the app ships with, by their path under the app's root. */
  asset: {
    json<T>(path: string): Promise<T>;
    blob(path: string): Promise<Blob>;
    /** A picture, or null if it is not there. */
    bitmap(path: string): Promise<ImageBitmap | null>;
  };

  /** Decodes the picture behind an object URL. */
  bitmapFromURL(url: string): Promise<ImageBitmap>;
  /** The file behind an object URL, or null. */
  blobFromURL(url: string): Promise<Blob | null>;

  /** What the button that calls `deliver` says. */
  deliverLabel: string;
  /** Hands a finished PNG on: the share sheet, a download, or the photo album. */
  deliver(blob: Blob, name: string, title: string): Promise<void>;

  /** A light tap under the finger, where there is one to give. */
  haptic(): void;

  /** What the host keeps of the window, in CSS pixels: how far in from each edge the controls
   *  start, and the buttons of its own that lie over the page (`blocks`). */
  insets(): Insets;
}
