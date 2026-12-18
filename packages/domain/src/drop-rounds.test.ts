import { describe, it, expect } from 'vitest';
import { applyDropRounds } from './drop-rounds.js';

describe('applyDropRounds', () => {
  it('drops the single lowest round', () => {
    expect(applyDropRounds([15, 36, 41, 30, 36, 30, 41, 41], 1)).toEqual({
      countedTotal: 255,
      droppedIndices: [0],
    });
  });

  it('treats a DNS (null) round as 0 and drops it first', () => {
    expect(applyDropRounds([36, 18, null, 25, 35], 1)).toEqual({
      countedTotal: 114,
      droppedIndices: [2],
    });
  });

  it('drops the most recent round when several tie for lowest', () => {
    expect(applyDropRounds([21, 30, 36, 21, 41, 21, 21, 21], 1)).toEqual({
      countedTotal: 191,
      droppedIndices: [7],
    });
    expect(applyDropRounds([null, 20, null], 1).droppedIndices).toEqual([2]);
  });

  it('drops multiple rounds when asked', () => {
    expect(applyDropRounds([10, 5, 20, 1], 2)).toEqual({
      countedTotal: 30,
      droppedIndices: [1, 3],
    });
  });

  it('always keeps at least one round', () => {
    expect(applyDropRounds([12], 1)).toEqual({ countedTotal: 12, droppedIndices: [] });
    expect(applyDropRounds([5, 9], 3)).toEqual({ countedTotal: 9, droppedIndices: [0] });
  });

  it('drops nothing with zero drops or no rounds', () => {
    expect(applyDropRounds([4, 8], 0)).toEqual({ countedTotal: 12, droppedIndices: [] });
    expect(applyDropRounds([], 1)).toEqual({ countedTotal: 0, droppedIndices: [] });
  });

  it('treats a negative or fractional drop count as whole non-negative', () => {
    expect(applyDropRounds([4, 8], -2)).toEqual({ countedTotal: 12, droppedIndices: [] });
    expect(applyDropRounds([4, 8, 1], 1.9)).toEqual({ countedTotal: 12, droppedIndices: [2] });
  });
});
