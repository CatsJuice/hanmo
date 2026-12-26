// Port of apps/ios/Hanmo/Models/ArtworkStore.swift: work metadata, folders, and per-work blobs
// (gzip-compressed ink layers and recording, and a JPEG thumbnail). Where they are kept is the
// host's business (IndexedDB in a browser, see host/).
import { decodeRecording, encodeRecording, isReplayable, newArtwork, type Artwork, type GuideConfig, type InkRecording, type PaperSize, type WorkFolder } from '@hanmo/core';
import { EMBED, firstEngaged } from './embed';
import { host } from './host';
import { inkPicture, rebuildInk } from './rebuild';

/** Everything a work keeps in the blob store, by key suffix. */
const BLOBS = ['ink', 'fine', 'strokes', 'thumb', 'copybook'];

const compress = (data: ArrayBuffer | ArrayBufferView) => host.gzip(data);
const decompress = (blob: Blob) => host.gunzip(blob);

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
  /** Samples shown by their thumbnails only, on the home page: their recordings are fetched once
   *  the visitor uses the app, and until then they cannot be opened (and show no progress). */
  deferred = new Set<string>();
  private listeners = new Set<Listener>();
  private version = 0;
  private saveSeq = 0;
  private pendingInk = new Map<string, { seq: number; ink: Uint16Array; fine: ArrayBuffer | null; recording: InkRecording | null }>();
  private saveChain = new Map<string, Promise<void>>();
  private preparingRun: Promise<void> | null = null;
  private prepareAgain = false;

  constructor() {
    this.ready = this.load();
  }

  subscribe = (l: Listener) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };

  /** Changes whenever anything in the store does, for useSyncExternalStore. */
  getVersion = () => this.version;

  /** True when persistent browser/container storage is unavailable and works live only in memory. */
  get ephemeral() {
    return !!host.db.ephemeral;
  }

  private emit() {
    this.version++;
    for (const l of this.listeners) l();
  }

  private sortWorks() {
    this.works.sort((a, b) => b.updatedAt - a.updatedAt);
  }

  private async load() {
    await host.ready;
    this.sampleIDs = this.keptSampleIDs();
    await host.db.open();
    this.works = await host.db.all<Artwork>('works');
    this.folders = (await host.db.all<WorkFolder>('folders')).sort((a, b) => a.createdAt - b.createdAt);
    // A first visit waits for the samples, so that the library opens with them in it. Later on
    // the library is laid out at once, and a sample added to the site since comes in after.
    const returning = !!host.kv.get('hanmo.samplesAdded');
    const samples = returning ? null : await this.sampleMetas();
    this.sortWorks();
    // A work whose folder is gone belongs on the top level.
    const known = new Set(this.folders.map((f) => f.id));
    for (const w of this.works) {
      if (w.folderID && !known.has(w.folderID)) {
        w.folderID = null;
        void this.put('works', w).catch(() => {});
      }
    }
    // Laid out at once from their sizes; the pictures follow.
    this.loaded = true;
    this.emit();
    void this.fill(samples);
  }

  /** Everything that is not needed to lay the gallery out: thumbnails, then the samples' files,
   *  then (once the visitor uses the app) their ink. */
  private async fill(first: { meta: Artwork; slug: string }[] | null) {
    let samples = first;
    if (!samples) {
      samples = await this.sampleMetas();
      if (samples.length) {
        this.sortWorks();
        this.emit();
      }
    }
    void this.learnSamples();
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
    // not take the page's main thread or download 3.7MB of stroke payloads while the page is just being read.
    void firstEngaged.then(() => this.prepareInk());
  }

  // MARK: Samples

  /** The ids of the works the site comes with, as last read from it. */
  private sampleIDs = this.keptSampleIDs();

  private keptSampleIDs() {
    try {
      return new Set(JSON.parse(host.kv.get('hanmo.sampleIDs') ?? '[]') as string[]);
    } catch {
      return new Set<string>();
    }
  }

  /** One of the works the site comes with (and not a copy of one): the gallery marks it. */
  isSample(work: Artwork) {
    return this.sampleIDs.has(work.id);
  }

  private async learnSamples() {
    try {
      const ids = await host.asset.json<string[]>('samples/ids.json');
      if (ids.length === this.sampleIDs.size && ids.every((id) => this.sampleIDs.has(id))) return;
      this.sampleIDs = new Set(ids);
      host.kv.set('hanmo.sampleIDs', JSON.stringify(ids));
      this.emit();
    } catch {
      /* offline: marked as they were last time */
    }
  }

  /**
   * The first time the library opens, the sample works go into it. Their metadata is read first
   * (all at once) so they can be laid out straight away; their recording and thumbnail follow in
   * `addSamples`, and their ink is written from the recording afterwards (see `prepareInk`).
   */
  private async sampleMetas(): Promise<{ meta: Artwork; slug: string }[]> {
    try {
      const all = await host.asset.json<string[]>('samples/index.json');
      // Each sample is offered once: the first visit, or the first after it was added to the site.
      const offered = this.offeredSamples();
      const slugs = all.filter((slug) => !offered.has(slug));
      if (!slugs.length) return [];
      const known = new Set(this.works.map((w) => w.id));
      const metas = await Promise.all(
        slugs.map(async (slug) => ({ slug, meta: await host.asset.json<Artwork>(`samples/${slug}/meta.json`) })),
      );
      const fresh = metas.filter((m) => !known.has(m.meta.id));
      // Already in the library: nothing more to fetch for those.
      this.noteOffered(slugs.filter((slug) => !fresh.some((f) => f.slug === slug)));
      // In the library for now, but not stored until their files are (see `addSamples`).
      for (const { meta } of fresh) {
        this.works.push(meta);
        this.incoming.add(meta.id);
      }
      return fresh;
    } catch (e) {
      // Offline or the files are missing: try again next time.
      console.warn('Sample works not added', e);
      return [];
    }
  }

  /** The samples the site first came with. A browser that added its samples before each was kept
   *  track of by name has been offered these, and no others. */
  private static firstSamples = ['bamboo', 'fu', 'furuike', 'goyo', 'jingyesi', 'mountains', 'plum', 'qianziwen', 'still-water', 'yong'];

  private offeredSamples(): Set<string> {
    try {
      const kept = host.kv.get('hanmo.samplesOffered');
      if (kept) return new Set(JSON.parse(kept) as string[]);
    } catch {
      /* unreadable: as if nothing had been offered since the first samples */
    }
    return new Set(host.kv.get('hanmo.samplesAdded') ? ArtworkStore.firstSamples : []);
  }

  private noteOffered(slugs: string[]) {
    if (!slugs.length) return;
    const offered = this.offeredSamples();
    for (const slug of slugs) offered.add(slug);
    host.kv.set('hanmo.samplesOffered', JSON.stringify([...offered].sort()));
    host.kv.set('hanmo.samplesAdded', '1');
  }

  private deferredEmbedSamples: { meta: Artwork; slug: string; thumb?: Blob }[] = [];

  private async addSamples(samples: { meta: Artwork; slug: string }[]) {
    if (EMBED) {
      // In embedded mode on the landing page, fetch only lightweight thumbnails upfront;
      // defer multi-MB `strokes.bin` downloads and IndexedDB writes until the visitor engages.
      // Separate thumbnail readiness (`incoming` cleared so `hanmo:ready` fires and the page enables
      // pointer events) from edit readiness (`deferred` set so a card cannot open blank before rebuild).
      const engagedList: { meta: Artwork; slug: string; thumb: Blob }[] = [];
      await Promise.all(
        samples.map(async ({ meta, slug }) => {
          try {
            const thumb = await host.asset.blob(`samples/${slug}/thumb.jpg`);
            if (!this.works.some((w) => w.id === meta.id)) return;
            const old = this.thumbnails.get(meta.id);
            if (old) URL.revokeObjectURL(old);
            this.thumbnails.set(meta.id, URL.createObjectURL(thumb));
            this.deferred.add(meta.id);
            engagedList.push({ meta, slug, thumb });
          } catch (e) {
            console.warn('Sample thumbnail not loaded', meta.title, e);
            this.works = this.works.filter((w) => w.id !== meta.id);
          } finally {
            this.incoming.delete(meta.id);
          }
          this.emit();
        }),
      );
      this.deferredEmbedSamples.push(...engagedList);
      return;
    }
    await this.commitSamples(samples);
  }

  private async commitSamples(samples: { meta: Artwork; slug: string; thumb?: Blob }[]) {
    await Promise.all(
      samples.map(async ({ meta, slug, thumb: cachedThumb }) => {
        try {
          const [strokes, thumb] = await Promise.all([
            host.asset.blob(`samples/${slug}/strokes.bin`),
            cachedThumb ? Promise.resolve(cachedThumb) : host.asset.blob(`samples/${slug}/thumb.jpg`),
          ]);
          if (!this.works.some((w) => w.id === meta.id)) return;
          if (host.db.saveWork) {
            await host.db.saveWork(meta, [[`${meta.id}/strokes`, strokes], [`${meta.id}/thumb`, thumb]], []);
          } else {
            await this.putBlob(`${meta.id}/strokes`, strokes);
            await this.putBlob(`${meta.id}/thumb`, thumb);
            await this.put('works', meta);
          }
          if (!cachedThumb) {
            const old = this.thumbnails.get(meta.id);
            if (old) URL.revokeObjectURL(old);
            this.thumbnails.set(meta.id, URL.createObjectURL(thumb));
          }
          this.noteOffered([slug]);
          // Mark as `preparing` BEFORE clearing `incoming` so there is zero gap where a card opens blank.
          if (meta.replayable !== false && !this.preparing.has(meta.id)) this.preparing.set(meta.id, 0);
        } catch (e) {
          // Not noted: it is tried again next time.
          console.warn('Sample work not added', meta.title, e);
          this.works = this.works.filter((w) => w.id !== meta.id);
          this.preparing.delete(meta.id);
        }
        this.incoming.delete(meta.id);
        this.emit();
      }),
    );
  }

  /** Writes the ink of every work that has a playable recording but no ink yet, one at a time. */
  private prepareInk(): Promise<void> {
    if (this.preparingRun) {
      // The run under way may be past its look through the works: look again when it ends.
      this.prepareAgain = true;
      return this.preparingRun;
    }
    this.preparingRun = (async () => {
      try {
        if (this.deferredEmbedSamples.length) {
          const batch = this.deferredEmbedSamples.splice(0);
          // Now that they are being fetched, they show their progress.
          for (const { meta } of batch) {
            this.deferred.delete(meta.id);
            if (meta.replayable !== false && this.works.some((w) => w.id === meta.id)) this.preparing.set(meta.id, 0);
          }
          this.emit();
          await this.commitSamples(batch);
        }
        const todo: Artwork[] = [];
        for (const w of this.works) {
          if (this.pendingInk.has(w.id) || (await host.db.hasBlob(`${w.id}/ink`))) {
            if (this.preparing.has(w.id)) this.preparing.delete(w.id);
            continue;
          }
          const recording = await this.loadRecording(w);
          if (isReplayable(recording)) todo.push(w);
          else if (this.preparing.has(w.id)) this.preparing.delete(w.id);
        }
        if (!todo.length) {
          this.emit();
          return;
        }
        for (const w of todo) if (!this.preparing.has(w.id)) this.preparing.set(w.id, 0);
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
      } finally {
        this.preparingRun = null;
        if (this.prepareAgain) {
          this.prepareAgain = false;
          void this.prepareInk();
        }
      }
    })();
    return this.preparingRun;
  }

  private async rebuild(work: Artwork, progress?: (p: number) => void, urgent = false) {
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
        progress?.(p);
        this.emit();
      },
      gone,
      urgent,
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

  private put(store: 'works' | 'folders', value: { id: string }) {
    return host.db.put(store, value);
  }

  private putBlob(key: string, blob: Blob) {
    return host.db.putBlob(key, blob);
  }

  private getBlob(key: string): Promise<Blob | undefined> {
    return host.db.getBlob(key);
  }

  /** Initiates a consistent snapshot of `keys` synchronously so a concurrent `delete` cannot wipe
   *  the source blobs while an earlier async step (such as `blobFromURL`) is still awaiting. */
  private snapshotBlobs(keys: string[]): Promise<Map<string, Blob>> {
    if (host.db.getBlobs) return host.db.getBlobs(keys);
    const reqs = keys.map((k) => this.getBlob(k).then((b) => [k, b] as const));
    return Promise.all(reqs).then((entries) => {
      const out = new Map<string, Blob>();
      for (const [k, b] of entries) if (b) out.set(k, b);
      return out;
    });
  }

  // MARK: Folders

  worksIn(folder: string | null) {
    return this.works.filter((w) => w.folderID === folder);
  }

  createFolder(name: string): WorkFolder {
    const folder = { id: crypto.randomUUID(), name, createdAt: Date.now() };
    this.folders.push(folder);
    void this.put('folders', folder).catch(() => {});
    this.emit();
    return folder;
  }

  renameFolder(id: string, name: string) {
    const f = this.folders.find((x) => x.id === id);
    if (!f) return;
    f.name = name;
    void this.put('folders', f).catch(() => {});
    this.emit();
  }

  /** Removes the folder only; what was in it goes back to the top level. */
  deleteFolder(id: string) {
    this.move(new Set(this.worksIn(id).map((w) => w.id)), null);
    this.folders = this.folders.filter((f) => f.id !== id);
    void host.db.remove('folders', id).catch(() => {});
    this.emit();
  }

  move(ids: Set<string>, folder: string | null) {
    for (const w of this.works) {
      if (ids.has(w.id) && w.folderID !== folder) {
        w.folderID = folder;
        void this.put('works', w).catch(() => {});
      }
    }
    this.emit();
  }

  // MARK: Works

  create(title: string, paperID: string, size: PaperSize, guide: GuideConfig, folderID: string | null = null): Artwork {
    const work = { ...newArtwork(title, paperID, size, guide), folderID };
    this.works.unshift(work);
    void this.put('works', work).catch(() => {});
    this.emit();
    return work;
  }

  /** A second copy of a work, ink and all, filed next to the original. */
  duplicate(work: Artwork): Artwork {
    const now = Date.now();
    const copy: Artwork = { ...structuredClone(work), id: crypto.randomUUID(), title: `${work.title} 副本`, createdAt: now, updatedAt: now };
    // 特效 stay with the work that came with them: a copy is a sheet like any other.
    const snowed = !!copy.snow;
    delete copy.snow;
    const inflight = this.pendingInk.get(work.id);
    const inflightSnap = inflight
      ? {
          ink: inflight.ink.slice(),
          fine: inflight.fine ? inflight.fine.slice(0) : null,
          recording: structuredClone(inflight.recording),
        }
      : null;
    // Capture source blobs synchronously BEFORE the first `await` (`blobFromURL`) so deleting the
    // original immediately after `duplicate(work)` cannot strip the copy of its ink or recording.
    const sourceKeys = inflightSnap ? [`${work.id}/thumb`, `${work.id}/copybook`] : BLOBS.map((k) => `${work.id}/${k}`);
    const sourceSnapshot = this.snapshotBlobs(sourceKeys);
    const thumbUrl = this.thumbnails.get(work.id);

    this.incoming.add(copy.id);
    const i = this.works.findIndex((w) => w.id === copy.id);
    if (i >= 0) this.works[i] = structuredClone(copy);
    else this.works.unshift(structuredClone(copy));
    this.sortWorks();
    this.emit();

    // Copy all blobs before exposing the duplicate as ready so opening it immediately never sees blank ink.
    void (async () => {
      let succeeded = false;
      let needsRebuild = false;
      try {
        const [snap, urlThumb] = await Promise.all([
          sourceSnapshot,
          thumbUrl ? host.blobFromURL(thumbUrl) : Promise.resolve(null),
        ]);
        if (!this.works.some((w) => w.id === copy.id)) return;

        const puts: [string, Blob][] = [];
        const thumbBlob = urlThumb ?? snap.get(`${work.id}/thumb`) ?? null;
        if (thumbBlob) {
          this.thumbnails.set(copy.id, URL.createObjectURL(thumbBlob));
          puts.push([`${copy.id}/thumb`, thumbBlob]);
          this.emit();
        }
        if (inflightSnap) {
          puts.push([`${copy.id}/ink`, await compress(inflightSnap.ink)]);
          if (inflightSnap.fine) puts.push([`${copy.id}/fine`, await compress(inflightSnap.fine)]);
          if (inflightSnap.recording) {
            puts.push([`${copy.id}/strokes`, await compress(new TextEncoder().encode(encodeRecording(inflightSnap.recording)))]);
          }
          const cb = snap.get(`${work.id}/copybook`);
          if (cb) puts.push([`${copy.id}/copybook`, cb]);
        } else {
          for (const k of BLOBS) {
            if (k === 'thumb' && thumbBlob) continue;
            const blob = snap.get(`${work.id}/${k}`);
            if (blob) puts.push([`${copy.id}/${k}`, blob]);
          }
        }

        const hasInk = puts.some(([k]) => k === `${copy.id}/ink`);
        const hasStrokes = puts.some(([k]) => k === `${copy.id}/strokes`);
        const expectsPayload = (copy.inkWidth > 0 && copy.inkHeight > 0) || !!copy.replayable;
        if (expectsPayload && !hasInk && !hasStrokes) {
          throw new Error('Source work ink and recording are missing');
        }
        if (!this.works.some((w) => w.id === copy.id)) return;

        const latest = this.works.find((w) => w.id === copy.id) ?? copy;
        if (latest.replayable && !hasStrokes) latest.replayable = false;
        if (latest.copybook && !puts.some(([k]) => k === `${copy.id}/copybook`)) delete latest.copybook;
        if (!hasInk && hasStrokes) {
          needsRebuild = true;
          this.preparing.set(copy.id, 0);
        }

        if (host.db.saveWork) {
          await host.db.saveWork(latest, puts, []);
        } else {
          for (const [k, b] of puts) await this.putBlob(k, b);
          await this.put('works', latest);
        }
        succeeded = true;
        if (snowed && hasInk && this.works.some((w) => w.id === copy.id)) await this.redrawThumbnail(latest);
      } catch (e) {
        console.warn('Could not duplicate work', work.title, e);
        if (this.works.some((w) => w.id === copy.id)) {
          this.delete(new Set([copy.id]));
        }
      } finally {
        if (succeeded) {
          this.incoming.delete(copy.id);
          this.emit();
          if (needsRebuild) void this.prepareInk();
        }
      }
    })();
    return copy;
  }

  update(work: Artwork): Promise<void> {
    const copy = structuredClone(work);
    const i = this.works.findIndex((w) => w.id === work.id);
    if (i >= 0) this.works[i] = copy;
    else this.works.unshift(copy);
    this.sortWorks();
    const done = this.put('works', copy).then(() => {});
    done.catch(() => {});
    this.emit();
    return done;
  }

  delete(ids: Set<string>) {
    host.db.removeWorks([...ids], [...ids].flatMap((id) => BLOBS.map((k) => `${id}/${k}`)));
    for (const id of ids) {
      this.pendingInk.delete(id);
      this.saveChain.delete(id);
      this.incoming.delete(id);
      this.preparing.delete(id);
      this.deferred.delete(id);
      const url = this.thumbnails.get(id);
      if (url) URL.revokeObjectURL(url);
      this.thumbnails.delete(id);
    }
    this.works = this.works.filter((w) => !ids.has(w.id));
    this.emit();
  }

  /**
   * Puts a sample work back as it came with the site: its writing, paper, size, guides,
   * decoration and effects; whatever was written or changed on it since is gone. It stays in the
   * folder it was filed in. Its ink is written again from the recording, as the first time
   * (`progress` 0…1). The work as it is now, or null if it is not a sample or the files could
   * not be fetched.
   */
  async resetSample(work: Artwork, progress?: (p: number) => void): Promise<Artwork | null> {
    if (!this.isSample(work)) return null;
    let found: { slug: string; meta: Artwork } | null = null;
    try {
      const slugs = await host.asset.json<string[]>('samples/index.json');
      for (const slug of slugs) {
        const meta = await host.asset.json<Artwork>(`samples/${slug}/meta.json`);
        if (meta.id === work.id) {
          found = { slug, meta };
          break;
        }
      }
      if (!found) return null;
      const { slug } = found;
      const [strokes, thumb] = await Promise.all([host.asset.blob(`samples/${slug}/strokes.bin`), host.asset.blob(`samples/${slug}/thumb.jpg`)]);
      await host.db.deleteBlobs(BLOBS.map((k) => `${work.id}/${k}`));
      await this.putBlob(`${work.id}/strokes`, strokes);
      await this.putBlob(`${work.id}/thumb`, thumb);
      const old = this.thumbnails.get(work.id);
      if (old) URL.revokeObjectURL(old);
      this.thumbnails.set(work.id, URL.createObjectURL(thumb));
    } catch (e) {
      console.warn('Sample not put back', work.title, e);
      return null;
    }
    const fresh: Artwork = { ...structuredClone(found.meta), folderID: work.folderID };
    await this.update(fresh);
    this.preparing.set(work.id, 0);
    this.emit();
    try {
      await this.rebuild(fresh, progress, true);
    } finally {
      this.preparing.delete(work.id);
      this.emit();
    }
    return this.works.find((w) => w.id === work.id) ?? null;
  }

  /** A new picture of a work whose ink is as it was (what lies on it changed). */
  async saveThumbnail(work: Artwork, thumbnail: Blob) {
    const old = this.thumbnails.get(work.id);
    if (old) URL.revokeObjectURL(old);
    this.thumbnails.set(work.id, URL.createObjectURL(thumbnail));
    this.emit();
    await this.putBlob(`${work.id}/thumb`, thumbnail);
  }

  /** Draws a work's thumbnail again from its saved ink, off screen. */
  private async redrawThumbnail(work: Artwork) {
    try {
      const [ink, fine] = await Promise.all([this.loadInk(work), this.loadFine(work)]);
      if (!ink) return;
      const thumbnail = await inkPicture(work, ink, fine, 900);
      if (thumbnail && this.works.some((w) => w.id === work.id)) await this.saveThumbnail(work, thumbnail);
    } catch (e) {
      console.warn('Thumbnail not drawn again', work.title, e);
    }
  }

  /** Raw RGBA16F ink layer (absorbance) and the display-resolution detail layer.
   *  `recording` is how the ink was written; null removes any older one. */
  async saveInk(work: Artwork, ink: Uint16Array, fine: ArrayBuffer | null, recording: InkRecording | null, thumbnail: Blob | null) {
    if (!this.works.some((w) => w.id === work.id)) return;
    const id = work.id;
    const seq = ++this.saveSeq;
    const updated: Artwork = { ...structuredClone(work), updatedAt: Date.now(), replayable: isReplayable(recording) };
    const idx = this.works.findIndex((w) => w.id === id);
    if (idx >= 0) this.works[idx] = updated;
    else this.works.unshift(updated);
    this.sortWorks();
    this.pendingInk.set(id, { seq, ink, fine, recording });
    if (thumbnail) {
      const old = this.thumbnails.get(id);
      if (old) URL.revokeObjectURL(old);
      this.thumbnails.set(id, URL.createObjectURL(thumbnail));
    }
    this.emit();

    const prev = this.saveChain.get(id) ?? Promise.resolve();
    const run = prev
      .catch(() => {})
      .then(async () => {
        if (this.pendingInk.get(id)?.seq !== seq || !this.works.some((w) => w.id === id)) return;
        const puts: [string, Blob][] = [];
        const deletes: string[] = [];
        if (thumbnail) puts.push([`${id}/thumb`, thumbnail]);
        if (recording) puts.push([`${id}/strokes`, await compress(new TextEncoder().encode(encodeRecording(recording)))]);
        else deletes.push(`${id}/strokes`);
        puts.push([`${id}/ink`, await compress(ink)]);
        if (fine) puts.push([`${id}/fine`, await compress(fine)]);
        else deletes.push(`${id}/fine`);

        if (this.pendingInk.get(id)?.seq !== seq || !this.works.some((w) => w.id === id)) return;
        const record = this.works.find((w) => w.id === id) ?? updated;
        if (host.db.saveWork) {
          await host.db.saveWork(record, puts, deletes);
        } else {
          for (const [k, b] of puts) await this.putBlob(k, b);
          if (deletes.length) await host.db.deleteBlobs(deletes);
          await this.put('works', record);
        }
        if (this.pendingInk.get(id)?.seq === seq) {
          this.pendingInk.delete(id);
          this.saveChain.delete(id);
        }
      });
    this.saveChain.set(id, run);
    await run;
  }

  /** How the work's ink was written, if that was recorded. */
  async loadRecording(work: Artwork): Promise<InkRecording | null> {
    const pending = this.pendingInk.get(work.id);
    if (pending) return pending.recording;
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
    if (!this.works.some((w) => w.id === work.id)) return;
    if (picture) await this.putBlob(`${work.id}/copybook`, picture);
    else await host.db.deleteBlob(`${work.id}/copybook`);
  }

  async loadCopybook(work: Artwork): Promise<Blob | null> {
    return (await this.getBlob(`${work.id}/copybook`)) ?? null;
  }

  async loadInk(work: Artwork): Promise<Uint16Array | null> {
    const pending = this.pendingInk.get(work.id);
    if (pending) return pending.ink.length === work.inkWidth * work.inkHeight * 4 ? pending.ink : null;
    const blob = await this.getBlob(`${work.id}/ink`);
    if (!blob) return null;
    try {
      const raw = new Uint16Array(await decompress(blob));
      return raw.length === work.inkWidth * work.inkHeight * 4 ? raw : null;
    } catch (e) {
      console.warn('Could not decompress ink for', work.title, e);
      return null;
    }
  }

  async loadFine(work: Artwork): Promise<ArrayBuffer | null> {
    const pending = this.pendingInk.get(work.id);
    if (pending) return pending.fine;
    const blob = await this.getBlob(`${work.id}/fine`);
    if (!blob) return null;
    try {
      return await decompress(blob);
    } catch (e) {
      console.warn('Could not decompress fine layer for', work.title, e);
      return null;
    }
  }
}

export const store = new ArtworkStore();
