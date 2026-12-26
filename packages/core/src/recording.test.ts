import { describe, expect, it } from 'vitest';
import { BrushState } from './brush';
import { PAPERS } from './models';
import { decodeRecording, encodeRecording, InkPlayer, InkRecorder, isReplayable, type PlaybackSheet } from './recording';
import { StrokeEngine, type BrushSample } from './stroke';

const sample = (x: number, time: number): BrushSample => ({ position: [x, 50], force: 0.5, altitude: 1.2, azimuth: [0.5, 0.5], time, isPencil: true });

function write(rec: InkRecorder, brush: BrushState, x: number) {
  const tag = rec.beginStroke(brush, PAPERS[0], 0.3, 0.42, sample(x, 10));
  rec.add(sample(x + 10, 10.05));
  rec.add(sample(x + 20, 10.1));
  rec.finish();
  return tag;
}

describe('InkRecorder', () => {
  it('keeps only what is on the sheet', () => {
    const rec = new InkRecorder();
    const brush = new BrushState();
    rec.reset(200, 100, null, true);
    const a = write(rec, brush, 0);
    write(rec, brush, 50);
    rec.undid(a);
    expect(rec.recording.ops.length).toBe(1);
    rec.redid(a);
    expect(rec.recording.ops.length).toBe(2);
    rec.clear();
    expect(rec.isReplayable).toBe(false);
    write(rec, brush, 0);
    expect(rec.recording.ops.length).toBe(1);
    expect(rec.isReplayable).toBe(true);
  });

  it('is not replayable over ink it did not see', () => {
    const rec = new InkRecorder();
    rec.reset(200, 100, null, false);
    write(rec, new BrushState(), 0);
    expect(rec.isReplayable).toBe(false);
  });

  it('carries on a recording made at another resolution', () => {
    const rec = new InkRecorder();
    rec.reset(400, 200, null, true);
    write(rec, new BrushState(), 100);
    const fine = rec.recording;
    rec.reset(200, 100, fine, false);
    expect(rec.isReplayable).toBe(true);
    expect(rec.recording.width).toBe(200);
    expect(rec.recording.ops[0].stroke!.samples[1]).toBe(50);
    rec.reset(200, 120, fine, false);
    expect(rec.isReplayable).toBe(false);
  });

  it('survives encoding', () => {
    const rec = new InkRecorder();
    rec.reset(200, 100, null, true);
    write(rec, new BrushState(), 0);
    const back = decodeRecording(encodeRecording(rec.recording))!;
    expect(isReplayable(back)).toBe(true);
    expect(Array.from(back.ops[0].stroke!.samples)).toEqual(Array.from(rec.recording.ops[0].stroke!.samples));
  });
});

describe('InkPlayer', () => {
  it('plays every sample, scaled to the sheet', () => {
    const rec = new InkRecorder();
    rec.reset(200, 100, null, true);
    write(rec, new BrushState(), 0);
    const engine = new StrokeEngine(new BrushState());
    const moves: number[] = [];
    const move = engine.move.bind(engine);
    engine.move = (s) => {
      moves.push(s.position[0]);
      move(s);
    };
    const sheet: PlaybackSheet = { evaporation: 0, beginStroke() {}, erase: () => null, eraseBox: () => null, clear() {} };
    const player = new InkPlayer(rec.recording, 2);
    while (player.clock < player.duration) player.advance(1 / 60, engine, sheet);
    expect(player.isFinished).toBe(true);
    // The engine also calls move itself, so positions can repeat.
    expect([...new Set(moves)].filter((x) => x > 0)).toEqual([20, 40]);
    expect(sheet.evaporation).toBeCloseTo(0.3);
  });

  it('flushes stroke stamps before erase or clear in a single high-speed advance', () => {
    const rec = new InkRecorder();
    const brush = new BrushState();
    brush.load = 0.8;
    rec.reset(200, 100, null, true);
    write(rec, brush, 20);
    rec.beginErase(0, 11);
    rec.erasedCell({ x0: 10, y0: 10, x1: 40, y1: 60 }, 11);
    rec.finish();
    write(rec, brush, 80);

    const events: string[] = [];
    const engine = new StrokeEngine(new BrushState());
    const sheet: PlaybackSheet = {
      evaporation: 0,
      beginStroke() {
        events.push('beginStroke');
      },
      applyStamps(contact) {
        if (contact.count > 0) events.push(`stamps:${Math.round(contact.data[2])}`);
      },
      erase: () => null,
      eraseBox() {
        events.push('eraseBox');
        return null;
      },
      clear() {
        events.push('clear');
      },
    };
    const base = rec.recording;
    const recording = {
      ...base,
      ops: [base.ops[0], base.ops[1], { kind: 'clear' as const, at: 12 }, base.ops[2]],
    };
    const player = new InkPlayer(recording);
    player.advance(20, engine, sheet);
    const tail = engine.takeStamps();
    if (tail.contact.count > 0) events.push(`stamps:${Math.round(tail.contact.data[2])}`);
    expect(events).toEqual(['beginStroke', 'stamps:20', 'beginStroke', 'eraseBox', 'clear', 'beginStroke', 'stamps:80']);
  });

  it('preserves stationary dwell seep across 1x, 4x, and 8x playback speeds (both 120Hz and 2-point)', () => {
    const measureSeep = (continuous120Hz: boolean, speed: number) => {
      const rec = new InkRecorder();
      const brush = new BrushState();
      brush.load = 1.0;
      rec.reset(200, 200, null, true);
      rec.beginStroke(brush, PAPERS[0], 0.3, 0.25, sample(100, 0));
      if (continuous120Hz) {
        for (let i = 1; i <= 120; i++) rec.add(sample(100, i / 120));
      } else {
        rec.add(sample(100, 1.0));
      }
      rec.finish();

      let seepWater = 0;
      let tickTotal = 0;
      const engine = new StrokeEngine(new BrushState());
      const origTick = engine.tick.bind(engine);
      engine.tick = (dt, now) => {
        tickTotal += dt;
        origTick(dt, now);
      };
      const sheet: PlaybackSheet = {
        evaporation: 0,
        beginStroke() {},
        applyStamps(_contact, seep) {
          for (let i = 0; i < seep.count; i++) seepWater += seep.data[i * 20 + 11];
        },
        erase: () => null,
        eraseBox: () => null,
        clear() {},
      };
      const player = new InkPlayer(rec.recording);
      while (player.clock < player.duration) {
        player.advance((1 / 60) * speed, engine, sheet, 100);
        const pending = engine.takeStamps();
        for (let i = 0; i < pending.seep.count; i++) seepWater += pending.seep.data[i * 20 + 11];
      }
      return { seepWater, tickTotal };
    };

    for (const continuous of [true, false]) {
      const s1 = measureSeep(continuous, 1);
      const s4 = measureSeep(continuous, 4);
      const s8 = measureSeep(continuous, 8);
      expect(s1.tickTotal).toBeCloseTo(1.0, 2);
      expect(s4.tickTotal).toBeCloseTo(1.0, 2);
      expect(s8.tickTotal).toBeCloseTo(1.0, 2);
      expect(s1.seepWater).toBeGreaterThan(0.5);
      expect(s4.seepWater).toBeGreaterThan(s1.seepWater * 0.92);
      expect(s8.seepWater).toBeGreaterThan(s1.seepWater * 0.92);
    }
  });

  it('rejects malformed recording JSON', () => {
    expect(decodeRecording('{"version":null,"ops":[]}')).toBeNull();
    expect(decodeRecording('{"version":1,"width":0,"height":100,"ops":[]}')).toBeNull();
    expect(decodeRecording('{"version":1,"width":100,"height":100,"ops":[{"kind":"stroke","at":0,"stroke":{"samples":123}}]}')).toBeNull();
  });
});
