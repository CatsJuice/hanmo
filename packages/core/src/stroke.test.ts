import { describe, expect, it } from 'vitest';
import { BrushState } from './brush';
import { simulationSize } from './models';
import { STAMP_FLOATS, StrokeEngine, type BrushSample } from './stroke';

const sample = (x: number, y: number, time: number, force = 0.4): BrushSample => ({
  position: [x, y],
  force,
  altitude: 1.1,
  azimuth: [0.6, 0.8],
  time,
  isPencil: true,
});

describe('StrokeEngine', () => {
  it('lays footprints along a stroke and drains the brush', () => {
    const brush = new BrushState();
    brush.load = 0.7;
    const engine = new StrokeEngine(brush);
    engine.begin(sample(100, 100, 0));
    for (let i = 1; i <= 30; i++) engine.move(sample(100 + i * 10, 100, i / 60));
    engine.end();
    const batch = engine.takeStamps();
    expect(batch.contact.count).toBeGreaterThan(30);
    expect(batch.contact.view.length).toBe(batch.contact.count * STAMP_FLOATS);
    expect(batch.max[0]).toBeGreaterThan(350);
    expect(brush.load).toBeLessThan(0.7);
    // Lists are handed over and fresh ones used next.
    expect(engine.takeStamps().contact.count).toBe(0);
  });

  it('leaves nothing with a dry brush', () => {
    const brush = new BrushState();
    const engine = new StrokeEngine(brush);
    engine.begin(sample(0, 0, 0));
    engine.move(sample(50, 0, 0.1));
    expect(engine.takeStamps().contact.count).toBe(0);
  });
});

describe('BrushState', () => {
  it('dips up to full and scrapes back to the floor', () => {
    const b = new BrushState();
    for (let i = 0; i < 100; i++) b.dip(1 / 60, 0.5);
    expect(b.load).toBeCloseTo(1);
    for (let i = 0; i < 50; i++) b.scrape(0.2, 0.5);
    expect(b.load).toBeGreaterThanOrEqual(0.45);
    expect(b.load).toBeLessThan(0.5);
  });
});

describe('simulationSize', () => {
  it('matches the iPad budget by default', () => {
    expect(simulationSize(46, 34)).toEqual({ width: 1840, height: 1360, pxPerCM: 40 });
  });
});
