/**
 * SRA domain package — league-owned business logic.
 * Pure functions only: no network, no database, no side effects.
 * See docs/domain/points-engine.md and docs/domain/penalty-ledger.md
 */

export function computeStandings(): never {
  throw new Error('not implemented');
}

export {
  computeDriverRoundScore,
  computeDriverSeasonTotal,
  computeTeamSeasonTotal,
  compareByCountback,
} from './points-engine.js';

export {
  emptyLedger,
  applyRuling,
  recordAttendance,
  recordAbsence,
  computeActivePp,
  getEligibility,
} from './penalty-ledger.js';

export {
  parseAcEvoSession,
  msToLaptime,
  isValidLap,
  aggregateHotLapLeaderboard,
} from './ac-evo/ac-evo-parser.js';

export {
  computeRacePositionPoints,
  computePole,
  totalRoundPoints,
  ACEVO_POSITION_POINTS,
  ACEVO_FASTEST_LAP_BONUS,
  ACEVO_POLE_BONUS,
} from './ac-evo/ac-evo-points.js';

export {
  parseAccSession,
  aggregateAccHotLapLeaderboard,
  computeAccEventKey,
  mapSessionType,
} from './acc/acc-parser.js';

export {
  ACC_CAR_MODEL_NAMES,
  ACC_CUP_CATEGORY_NAMES,
  ACC_CAR_CLASS_NAMES,
  ACC_CAR_MANUFACTURER_ICON_NAMES,
  ACC_CAR_MANUFACTURER_CDN_SLUGS,
  accCarModelName,
  accCarModelIdFromName,
  accCupCategoryName,
  accCarClassName,
  accCarManufacturerIconName,
} from './acc/acc-constants.js';

export {
  computeAccRacePoints,
  computeAccFastestQualifyingLapSteamId,
  totalAccRoundPoints,
  ACC_POSITION_POINTS,
  ACC_FASTEST_RACE_LAP_BONUS,
  ACC_FASTEST_QUALIFYING_LAP_BONUS,
} from './acc/acc-points.js';

export {
  sortStandingsWithTiebreak,
  type StandingsEntrant,
  type StandingsRoundResult,
} from './standings-order.js';

export { applyDropRounds, type DropRoundsResult } from './drop-rounds.js';

// UNUSED as of 2026-08-14: built for a Hot Stint Qualifying ingest pipeline
// that turned out to be unnecessary (that data already exists, correct,
// written by an external bot into acc_hotstint_leaderboard/
// classification_status — see supabase/migrations/
// 20260814_drop_hot_stint_ingest.sql). Kept, not deleted: it's a verified,
// tested implementation of gaps-and-islands rolling-average qualifying, on
// the same day this codebase started relying on someone else's version of
// the same computation — deleting it costs nothing to redo badly later.
// Left exported so it stays reachable without re-wiring if it's ever needed.
export {
  computeHotStintResults,
  type HotStintLapInput,
  type HotStintDriverResult,
} from './acc/hot-stint.js';

export {
  aggregateSweatshop,
  validPercent,
  validityTier,
  type ValidityTier,
  type SweatshopLapRow,
  type SweatshopDriverTotal,
} from './acc/sweatshop.js';

// ACC lap ledger (live lap/session counters). Mirrored in SRA-Bot's
// app/util/lap_ledger.py — keep the key + counting rules in step.
export {
  extractAccDriverLaps,
  accLedgerFileKeyFromEmperorUrl,
  accLedgerSourceFromBaseUrl,
  accSessionAtFromFileName,
  extractAccQualifying,
  type AccLedgerDriverLaps,
  type AccQualifyingLine,
} from './acc/lap-ledger.js';

export {
  extractAccValidLaps,
  computePrequalStandings,
  type AccValidLap,
  type PrequalLap,
  type PrequalEntryInput,
  type PrequalOptions,
  type PrequalDriverResult,
  type PrequalStandingRow,
} from './acc/prequal.js';

export {
  MAX_ROUND_POINTS,
  driverFloor,
  driverCeiling,
  teamFloor,
  teamCeiling,
  projectedTotal,
  titleStatuses,
  type TitleRaceEntrant,
  type TitleRaceInput,
  type TitleStatus,
} from './acc/title-race.js';

export {
  buildDriverRounds,
  buildTeamRounds,
  applyIndividualTeamDrops,
  pairOrphanEvents,
  type RoundEvent,
  type RoundRaceResult,
  type DriverRoundCell,
  type DriverRounds,
  type TeamRoundCell,
} from './acc/round-standings.js';

export {
  seasonNumbers,
  findNemesis,
  percentileOf,
  pickArchetype,
  finishTrend,
  finishSpread,
  type ArchetypeTraits,
  type WrappedRace,
  type WrappedEntry,
  type SeasonNumbers,
  type Nemesis,
  type Archetype,
  type ArchetypeKey,
} from './wrapped/wrapped.js';
