import type { ChampionshipInput, ChampionshipRoundInput, RaceNightInput } from './actions';
import { blankDivisionTarget, blankInput } from './blank';

// Event presets: the part of an event's setup that carries from one season to
// the next, saved under a name and copied into the New Event form.
//
// Pure, with no server or '@/' imports, so it can be called from server
// components and unit-tested directly. Stored as jsonb in
// championship_presets.template (see 20261217_championship_presets.sql).
//
// What a preset deliberately does NOT carry, and why:
//   - slug, title, registration key/season, standings key, SimGrid id,
//     results link: identity of ONE event; registration_key is UNIQUE.
//   - the single ACSM championship id and each division's ACSM id: UNIQUE in
//     championship_accsm_targets, so a copied GUID could only fail to save
//     or, worse, point a new season at last season's grid.
//   - registration open: always starts closed, so saving a copy can never
//     put an event live by accident. Opened once keys/season are set.
//   - round dates and hotlap-released: they belong to one season.
//   - teaser / concluded / sort order: listing state of one event.
//   - discord links: the form derives them from game + slug.

export type PresetRound = Pick<
  ChampionshipRoundInput,
  'track' | 'raceLength' | 'emperorTrack' | 'emperorRawTrackName'
>;

export type PresetTemplate = Pick<
  ChampionshipInput,
  | 'game'
  | 'classTag'
  | 'formatTag'
  | 'eventType'
  | 'classes'
  | 'logoUrl'
  | 'raceFormat'
  | 'raceDays'
  | 'rulesBullets'
  | 'maxTeamSize'
  | 'minTeamSize'
  | 'maxRegistrations'
  | 'allowedCars'
  | 'requiresDivision'
  | 'sharedCar'
  | 'raceNights'
> & {
  // The divisions the series runs, without their ACSM championship ids.
  divisionIds: string[];
  rounds: PresetRound[];
};

// Event form -> preset. Strips everything listed above.
export function inputToPreset(input: ChampionshipInput): PresetTemplate {
  return {
    game: input.game,
    classTag: input.classTag,
    formatTag: input.formatTag,
    eventType: input.eventType,
    classes: [...input.classes],
    logoUrl: input.logoUrl,
    raceFormat: input.raceFormat,
    raceDays: input.raceDays,
    rulesBullets: [...input.rulesBullets],
    maxTeamSize: input.maxTeamSize,
    minTeamSize: input.minTeamSize,
    maxRegistrations: input.maxRegistrations,
    allowedCars: [...input.allowedCars],
    requiresDivision: input.requiresDivision,
    sharedCar: input.sharedCar,
    raceNights: input.raceNights.map((n) => ({ divisionId: n.divisionId, dayOffset: n.dayOffset })),
    divisionIds: input.divisionTargets
      .map((t) => t.divisionId.trim())
      .filter((id) => id !== ''),
    rounds: input.rounds
      .filter((r) => r.track.trim() !== '')
      .map((r) => ({
        track: r.track,
        raceLength: r.raceLength,
        emperorTrack: r.emperorTrack,
        emperorRawTrackName: r.emperorRawTrackName,
      })),
  };
}

// ── Loading ──────────────────────────────────────────────────────────────
//
// The template comes back from jsonb, so nothing about its shape is
// guaranteed: it may predate a field, or have been hand-edited. Every field is
// read defensively and falls back to blankInput()'s value, so an old or odd
// preset produces a usable form rather than a crash.

const isRecord = (v: unknown): v is Record<string, unknown> =>
  typeof v === 'object' && v !== null && !Array.isArray(v);

const str = (v: unknown, fallback: string): string => (typeof v === 'string' ? v : fallback);
const bool = (v: unknown, fallback: boolean): boolean => (typeof v === 'boolean' ? v : fallback);
const strArr = (v: unknown, fallback: string[]): string[] =>
  Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string') : fallback;

function raceNightsFrom(v: unknown): RaceNightInput[] {
  if (!Array.isArray(v)) return [];
  return v
    .filter(isRecord)
    .map((n) => ({ divisionId: str(n.divisionId, ''), dayOffset: str(n.dayOffset, '0') }))
    .filter((n) => n.divisionId !== '');
}

function roundsFrom(v: unknown): ChampionshipRoundInput[] {
  if (!Array.isArray(v)) return [];
  return v
    .filter(isRecord)
    .filter((r) => typeof r.track === 'string' && r.track.trim() !== '')
    .map((r, i) => ({
      round: i + 1,
      track: str(r.track, ''),
      raceLength: str(r.raceLength, ''),
      emperorTrack: str(r.emperorTrack, ''),
      emperorRawTrackName: str(r.emperorRawTrackName, ''),
      startsAt: '',
      hotlapReleased: false,
    }));
}

// Preset -> a fresh New Event form. Identity fields come out blank and
// registration closed, whatever the stored template says.
export function presetToInput(template: unknown): ChampionshipInput {
  const base = blankInput();
  if (!isRecord(template)) return base;
  const t = template;

  return {
    ...base,
    game: str(t.game, base.game),
    classTag: str(t.classTag, base.classTag),
    formatTag: str(t.formatTag, base.formatTag),
    eventType: t.eventType === 'exhibition' ? 'exhibition' : 'championship',
    classes: strArr(t.classes, base.classes),
    logoUrl: str(t.logoUrl, base.logoUrl),
    raceFormat: str(t.raceFormat, base.raceFormat),
    raceDays: str(t.raceDays, base.raceDays),
    rulesBullets: strArr(t.rulesBullets, base.rulesBullets),
    maxTeamSize: str(t.maxTeamSize, base.maxTeamSize),
    minTeamSize: str(t.minTeamSize, base.minTeamSize),
    maxRegistrations: str(t.maxRegistrations, base.maxRegistrations),
    allowedCars: strArr(t.allowedCars, base.allowedCars),
    requiresDivision: bool(t.requiresDivision, base.requiresDivision),
    sharedCar: bool(t.sharedCar, base.sharedCar),
    raceNights: raceNightsFrom(t.raceNights),
    // Division rows with an empty ACSM id, ready for this season's GUIDs.
    divisionTargets: strArr(t.divisionIds, [])
      .filter((id) => id.trim() !== '')
      .map((divisionId) => ({ ...blankDivisionTarget(), divisionId })),
    rounds: roundsFrom(t.rounds),
    registrationOpen: false,
  };
}
