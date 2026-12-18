export type DropRoundsResult = {
  /** Sum of the rounds that still count after the drop. */
  countedTotal: number;
  /** Indices (into the input) of the dropped rounds, ascending. */
  droppedIndices: number[];
};

/**
 * Best-(N - drops)-of-N: removes each entrant's lowest-scoring rounds from
 * their total.
 *
 * - A null round (DNS / no result) scores 0, so a missed round is the first
 *   thing dropped.
 * - When rounds tie for lowest, the most recent one is dropped (same rule as
 *   computeDriverSeasonTotal in points-engine.ts).
 * - At least one round is always kept, so a one-race driver keeps that race.
 *
 * Adjustments and penalties that sit outside the rounds are the caller's to
 * add afterwards; they can never be dropped.
 */
export function applyDropRounds(
  roundPoints: readonly (number | null)[],
  drops: number,
): DropRoundsResult {
  const points = roundPoints.map((p) => p ?? 0);
  const dropCount = Math.min(Math.max(0, Math.floor(drops)), Math.max(0, points.length - 1));

  const droppedIndices = points
    .map((p, i) => ({ p, i }))
    // Lowest first; on a tie the later round comes first, so it gets dropped.
    .sort((a, b) => (a.p !== b.p ? a.p - b.p : b.i - a.i))
    .slice(0, dropCount)
    .map(({ i }) => i)
    .sort((a, b) => a - b);

  const dropped = new Set(droppedIndices);
  const countedTotal = points.reduce((sum, p, i) => (dropped.has(i) ? sum : sum + p), 0);

  return { countedTotal, droppedIndices };
}
