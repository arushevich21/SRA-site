import { applyDropRounds, sortStandingsWithTiebreak } from '@sra/domain';
import type { ExportedClassGroup, ExportedDriverStanding } from '../lib/standings-types';

// SimGrid's final total. `championshipPoints` is position points ONLY — it
// leaves out the +5 pole / fastest-lap bonuses that each race's `pointsTotal`
// includes, so showing it made a row's total disagree with its own round
// cells and ranked bonus-earners too low. `actualPoints` is the total after
// bonuses, drop rounds, penalties and admin adjustments. Older uploads may
// predate the field, hence the fallback.
function simgridTotal(entry: ExportedDriverStanding): number {
  return entry.actualPoints ?? entry.championshipPoints;
}

type ScoredStanding = ExportedDriverStanding & {
  total: number;
  droppedRounds: ReadonlySet<number>;
};

// Our own drop-round pass over SimGrid's per-race points. SimGrid's total is
// every round added up (plus adjustments), so dropping is subtracting the
// dropped rounds' points from it — admin adjustments and championship
// penalties stay exactly as SimGrid applied them, and are never dropped.
function score(entry: ExportedDriverStanding, dropRounds: number): ScoredStanding {
  const base = simgridTotal(entry);
  if (dropRounds <= 0) return { ...entry, total: base, droppedRounds: new Set() };

  const { droppedIndices } = applyDropRounds(
    entry.races.map((r) => r.pointsTotal),
    dropRounds,
  );
  const droppedPoints = droppedIndices.reduce((sum, i) => sum + (entry.races[i].pointsTotal ?? 0), 0);
  return { ...entry, total: base - droppedPoints, droppedRounds: new Set(droppedIndices) };
}

// Uploaded JSON carries a `position` per driver, but ties (equal totals)
// aren't resolved upstream — re-derive rank here so no two drivers ever share
// a position. Tie-break: more races participated (non-DNS) ranks higher;
// otherwise whoever's running total reached the tied value in the earliest
// round ranks higher. A dropped round still counts as participated, but adds
// nothing to the running total.
function withResolvedPositions(
  standings: ExportedDriverStanding[],
  dropRounds: number,
): ScoredStanding[] {
  const ordered = sortStandingsWithTiebreak(
    standings.map((raw) => {
      const entry = score(raw, dropRounds);
      return {
        entry,
        totalPoints: entry.total,
        rounds: entry.races.map((r, i) => ({
          points: r.dns ? null : entry.droppedRounds.has(i) ? 0 : (r.pointsTotal ?? 0),
        })),
      };
    }),
  );
  return ordered.map(({ entry }, i) => ({ ...entry, position: i + 1 }));
}

export function ClassGroupTable({
  group,
  dropRounds = 0,
}: {
  group: ExportedClassGroup;
  /** Each driver's N lowest rounds are struck out of their total. 0 = SimGrid's total as-is. */
  dropRounds?: number;
}) {
  const standings = withResolvedPositions(group.standings, dropRounds);
  const raceCount = standings[0]?.races.length ?? 0;

  return (
    <div>
      <p className="font-mono text-[15px] tracking-[.25em] uppercase text-txt-3 mb-2">
        {group.carClass}
      </p>
      <div className="overflow-x-auto">
        <table className="w-full border-collapse text-left">
          <thead>
            <tr className="border-b border-line">
              <th className="font-mono text-[15px] tracking-[.3em] uppercase text-txt-3 py-2 pr-3 w-8">P</th>
              <th className="font-mono text-[15px] tracking-[.3em] uppercase text-txt-3 py-2 pr-3">Driver</th>
              <th className="font-mono text-[15px] tracking-[.3em] uppercase text-txt-3 py-2 pr-3 w-10">#</th>
              <th className="font-sans text-[15px] text-txt-3 py-2 pr-3 hidden lg:table-cell">Car</th>
              <th className="font-mono text-[15px] tracking-[.3em] uppercase text-txt-3 py-2 pr-3 w-16 text-right">Pts</th>
              {Array.from({ length: raceCount }, (_, i) => (
                <th key={i} className="font-mono text-[15px] tracking-[.2em] uppercase text-txt-3 py-2 w-10 text-center hidden sm:table-cell">
                  R{i + 1}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {standings.map((entry) => (
              <tr key={entry.id} className="border-b border-line/30">
                <td className={`font-mono text-[15px] py-2 pr-3 ${entry.position <= 3 ? 'text-gold' : 'text-txt-2'}`}>
                  {entry.position}
                </td>
                <td className="font-display font-bold text-[16px] uppercase text-txt py-2 pr-3 truncate max-w-[180px]">
                  {entry.id}
                </td>
                <td className="font-mono text-[15px] text-txt-3 py-2 pr-3">
                  {entry.carNum}
                </td>
                <td className="font-sans text-[15px] text-txt-3 py-2 pr-3 truncate max-w-[200px] hidden lg:table-cell">
                  {entry.car}
                </td>
                <td className="font-mono text-[15px] text-gold-soft py-2 pr-3 text-right">
                  {entry.total}
                </td>
                {entry.races.map((race, ri) => {
                  const dropped = entry.droppedRounds.has(ri);
                  return (
                    <td
                      key={ri}
                      title={dropped ? 'Dropped round — not counted' : undefined}
                      className={[
                        'font-mono text-[15px] py-2 w-10 text-center hidden sm:table-cell',
                        dropped
                          ? 'line-through text-txt-3/40'
                          : race.dnf ? 'text-gold-deep' : race.dns ? 'text-txt-3/40' : race.pointsTotal == null ? 'text-txt-3/30' : 'text-txt-2',
                      ].join(' ')}
                    >
                      {race.pointsTotal == null ? '—' : race.dnf ? `${race.pointsTotal}*` : race.pointsTotal}
                    </td>
                  );
                })}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {dropRounds > 0 && (
        <p className="font-mono text-[12px] tracking-[.15em] uppercase text-txt-3/60 mt-3">
          Worst {dropRounds === 1 ? 'round' : `${dropRounds} rounds`} dropped — struck-through scores don&apos;t count
        </p>
      )}
    </div>
  );
}
