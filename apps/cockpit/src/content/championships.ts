export type ScheduleRound = {
  round: number;
  track: string;
  // Naked ISO datetime meaning Eastern wall-clock time (America/New_York —
  // interpreted DST-aware by lib/event-time.ts). Date-only = time TBA;
  // null = fully TBA.
  date: string | null;
  raceLength: string;
  emperorTrack?: string; // exact "TrackName,Layout" string for Emperor's leaderboard ?track= param
  emperorRawTrackName?: string; // raw Emperor track_name for hot-lap cache lookups, e.g. "Road Atlanta"
  // Admin-controlled: when true, this round's hot-lap board is published on the
  // Seasonal leaderboard (ACC / accsm1-7 championships). Default/absent = hidden.
  hotlapReleased?: boolean;
  // Per-division start overrides for a split-night series (GT3 Team Series:
  // D1/D3 Tuesday, D2/D4 Wednesday). Keyed by division id; a division absent
  // here races at this round's own `date`. Same naked-Eastern convention.
  // See championship_round_division_times (20260914b).
  divisionStartsAt?: Record<number, string>;
};

/**
 * When a given division actually races this round — its override if it has
 * one, else the round's own date.
 *
 * Every date-aware path for a split-night series must go through this rather
 * than reading `round.date` directly: `date` is only correct for the divisions
 * with no override, and using it for the others is wrong by a full day.
 */
export function roundStartsAtForDivision(
  round: ScheduleRound,
  divisionId: number | null,
): string | null {
  if (divisionId == null) return round.date;
  return round.divisionStartsAt?.[divisionId] ?? round.date;
}

// One division of a multi-division series, and the ACCSM championship that
// hosts it. Mirrors a championship_accsm_targets row (20260825h/i), which is
// the authoritative record — a series spans N ACCSM championships and nothing
// on `championships` itself can hold more than one.
export type AccsmTarget = {
  divisionId: number;
  emperorChampionshipId: string;
  divisionName: string;
};

export type ChampionshipContent = {
  simgridId: number | null;
  // The single Emperor championship this event IS. Mutually exclusive with
  // accsmTargets: an event is either one championship or a series spanning
  // several, never both. Read through accsmChampionshipIds(), not directly.
  emperorChampionshipId?: string;
  // The ACCSM championships this series spans, one per division, division
  // order. Absent/empty for a single-championship event.
  accsmTargets?: AccsmTarget[];
  standingsKey?: string;
  // Stable per-sim URL slug, e.g. /acc/championships/gt3-team-series-s19
  slug: string;
  game: 'ACC' | 'LMU' | 'AC Evo' | (string & {});
  classTag: string;
  formatTag?: string;
  // 'championship' (default) or 'exhibition' — shown as an extra tag chip.
  eventType?: 'championship' | 'exhibition';
  classes: string[];
  title: string;
  logo?: string;
  raceFormat: string;
  // Days/times racing happens, e.g. "Tuesday & Wednesday nights at 9:00 PM EDT" —
  // kept separate from raceFormat so the UI can show it on its own line.
  raceDays?: string;
  rulesBullets: string[];
  discordLinks: { label: string; url: string }[];
  resultsUrl: string | null;
  resultsLabel?: string; // defaults to "View on SimGrid" — override when resultsUrl points elsewhere
  schedule: ScheduleRound[];
  // Registration — only set on championships that accept team registration
  registrationKey?: string;      // stable slug stored in DB, e.g. 'acc-gt3-s19'
  registrationSeason?: string;   // DB season value, e.g. 's19'
  registrationOpen?: boolean;    // false/absent = form hidden
  maxTeamSize?: number;          // 2 for GT3 Sprint, 1-4 for Endurance
  // Minimum drivers per entry. 1 (default) = solo entries fine (Endurance,
  // LIAW). 2 on the GT3 Team Series, where a partner is required unless the
  // registrant has been granted solo permission by SRA-Bot. Enforced in
  // register_entry() — see 20260914d.
  minTeamSize?: number;
  allowedCars?: string[];        // car picker options
  // Whether entries are graded into divisions. True for the GT3 Team Series;
  // false for single-grid events like League in a Week, where a driver needs
  // no division assigned to sign up. Defaults true — see migration
  // 20260826_optional_divisions.sql.
  requiresDivision?: boolean;
  // Soft per-division DRIVER target shown as a count on the register page
  // ("34 / 55 drivers"). Advisory only — nothing blocks or waitlists on it.
  // Distinct from maxRegistrations, which is a HARD cap on confirmed ENTRIES
  // enforced by register_entry(). See 20260914c_division_driver_cap.sql.
  divisionDriverCap?: number;
  // HARD cap on confirmed entries (grid slots / cars), enforced by
  // register_entry(); entries past it are waitlisted. Unset = no cap.
  maxRegistrations?: number;
  // One car per team (Endurance), so an entry = a team. Off = one car per
  // driver (GT3 Team Series, LIAW), so an entry = a driver. See 20260915.
  sharedCar?: boolean;
  // Forces "coming soon" display everywhere (championship cards, sim overview)
  // even if a real schedule is populated — for series teased ahead of launch.
  teaserOnly?: boolean;
  // Season has finished racing — forces "Concluded" display instead of Active.
  concluded?: boolean;
};

// True when this event is graded into divisions that each run on their own
// ACCSM championship — the GT3 Team Series today. Such an event has no single
// emperor_championship_id; every GUID lives in accsmTargets.
export function isMultiDivision(c: ChampionshipContent): boolean {
  return (c.accsmTargets?.length ?? 0) > 0;
}

// Every ACCSM/Emperor championship this event spans, in division order. The
// single read path for all three things a GUID drives — standings lookups,
// race-result matching, and leaderboards — so no call site has to branch on
// whether it got a one-championship event or a four-division series.
export function accsmChampionshipIds(c: ChampionshipContent): string[] {
  if (c.accsmTargets?.length) return c.accsmTargets.map((t) => t.emperorChampionshipId);
  return c.emperorChampionshipId ? [c.emperorChampionshipId] : [];
}

// The target for one division, or null when this event doesn't run that
// division (a series can legitimately skip one — a division with too few
// entries simply has no ACCSM championship).
export function accsmTargetForDivision(
  c: ChampionshipContent,
  divisionId: number,
): AccsmTarget | null {
  return c.accsmTargets?.find((t) => t.divisionId === divisionId) ?? null;
}

/** One night a round is raced on, and which divisions race it. */
export type RoundNight = {
  startsAt: string | null;
  /**
   * Divisions racing this night. EMPTY means "everyone" — either the series
   * isn't graded, or every division races the same night — and the caller
   * should then show no division labels at all rather than listing all four.
   */
  divisionIds: number[];
};

/**
 * Splits a round into the nights it is actually raced on.
 *
 * A split-night series runs one round across two evenings (GT3 S19: D1/D3
 * Tuesday, D2/D4 Wednesday), so anything presenting a round to a driver — the
 * schedule list, the calendar grid — has to show both, and show which
 * divisions belong to each. Rendering only `round.date` tells half the grid
 * the wrong night.
 *
 * Returns a single unlabelled night whenever there is nothing to distinguish:
 * an ungraded series, or one where every division happens to race together.
 * Labelling that case with all four badges would be noise.
 */
export function roundNights(round: ScheduleRound, divisionIds: number[]): RoundNight[] {
  if (divisionIds.length === 0) return [{ startsAt: round.date, divisionIds: [] }];

  const byStart = new Map<string, number[]>();
  for (const divisionId of [...divisionIds].sort((a, b) => a - b)) {
    // '' stands in for a fully-TBA round so it groups like any other value;
    // converted back to null on the way out.
    const key = roundStartsAtForDivision(round, divisionId) ?? '';
    const existing = byStart.get(key);
    if (existing) existing.push(divisionId);
    else byStart.set(key, [divisionId]);
  }

  if (byStart.size <= 1) return [{ startsAt: round.date, divisionIds: [] }];

  return [...byStart.entries()]
    .map(([startsAt, ids]) => ({ startsAt: startsAt === '' ? null : startsAt, divisionIds: ids }))
    // Chronological, so the first night listed is the first one raced. A TBA
    // night sorts last — it has no date to place it by.
    .sort((a, b) => (a.startsAt ?? '￿').localeCompare(b.startsAt ?? '￿'));
}

export function getStandingsKey(c: ChampionshipContent): string | undefined {
  return c.standingsKey ?? (c.simgridId != null ? String(c.simgridId) : undefined);
}

export const CHAMPIONSHIPS: ChampionshipContent[] = [
  {
    simgridId: null,
    slug: 'gt3-team-series-s19',
    game: 'ACC',
    classTag: 'GT3',
    formatTag: 'Sprint',
    classes: ['GT3'],
    title: 'GT3 Team Series — Season 19',
    logo: '/badges/gt3_team_series_logo.png',
    raceFormat: '60 min race · 10 min qualifying',
    raceDays: 'Tuesday & Wednesday nights at 9:00 PM EDT',
    rulesBullets: [
      'Divisions 1 & 3 race on Tuesday nights, Divisions 2 & 4 race on Wednesday nights',
      'Required pit stop with tire change, no refueling allowed (58 minute pit window)',
      'Qualifying requirement: 5-lap hot stint',
      'Sign-in required',
      'Stewarding: penalty submissions within 24 hours of race start',
      'The organizer reserves the right to apply a custom BoP (Balance of Performance)',
    ],
    discordLinks: [
      { label: 'Series Rules', url: 'https://discord.com/channels/915686674833498203/919069839476293683' },
      { label: 'Schedule', url: '/acc/championships/gt3-team-series-s19/calendar' },
      { label: 'Registration', url: '/acc/championships/gt3-team-series-s19/register' },
    ],
    resultsUrl: null,
    schedule: [],
    registrationKey: 'acc-gt3-s19',
    registrationSeason: 's19',
    registrationOpen: false,
    teaserOnly: true,
    maxTeamSize: 2,
    allowedCars: [
      'AMR V12 Vantage GT3',
      'AMR V8 Vantage GT3',
      'Audi R8 LMS GT3 Evo 2',
      'Bentley Continental GT3',
      'BMW M4 GT3',
      'BMW M6 GT3',
      'Emil Frey Jaguar G3',
      'Ferrari 296 GT3',
      'Ferrari 488 GT3 Evo',
      'Ford Mustang GT3',
      'Honda NSX GT3 Evo',
      'Lamborghini Huracán GT3 EVO2',
      'Lexus RC F GT3',
      'McLaren 650S GT3',
      'McLaren 720S GT3',
      'McLaren 720S GT3 Evo',
      'Mercedes-AMG GT3 EVO',
      'Nissan GT-R Nismo GT3',
      'Porsche 991 II GT3 R',
      'Porsche 992 GT3 R',
      'Reiter Engineering R-EX GT3',
    ],
  },
  {
    simgridId: null,
    standingsKey: 'endurance-s3',
    slug: 'gt3-endurance-s3',
    game: 'ACC',
    classTag: 'GT3',
    formatTag: 'Endurance',
    classes: ['GT3'],
    title: 'SRA GT3 Endurance Series — Season 3',
    logo: '/badges/endurance-series_logo.png',
    teaserOnly: true,
    raceFormat: '65 min stint timer · Refueling not fixed · Unlimited tires · Live stewarding',
    raceDays: 'Saturdays',
    rulesBullets: [
      '1–4 drivers per team',
      '3 divisions: Open, Silver, and Bronze',
      '65 minute stint timer, refueling time not fixed, unlimited tire sets',
      'Pre-qualification server opens ~4 weeks before each event',
      'Qualification: average of team\'s best 3 valid laps per driver',
      'Minimum qualifying time: 106% of pole position',
      'Points for pole position: 5 per class · Points for fastest lap: 5',
      'Teams with a member who does not qualify will be removed from the entry list',
      '5 at-fault penalties = disqualification (steward\'s discretion)',
      'Live stewarding with ticket system for non-contact incidents',
      'Custom BoP applies: simracingalliance.com/about/custom_bop',
    ],
    discordLinks: [
      { label: 'Series Rules', url: 'https://discord.com/channels/915686674833498203/919069800863514664' },
      { label: 'Schedule', url: '/acc/championships/gt3-endurance-s3/calendar' },
      { label: 'Registration', url: '/acc/championships/gt3-endurance-s3/register' },
    ],
    resultsUrl: null,
    schedule: [
      { round: 1, track: 'COTA', date: '2026-06-27T15:10:00', raceLength: '6h' },
      { round: 2, track: 'Hungaroring', date: '2026-08-01', raceLength: '6h' },
      { round: 3, track: 'Kyalami', date: '2026-09-12', raceLength: '9h' },
      { round: 4, track: 'Watkins Glen', date: '2026-10-10', raceLength: '6h' },
      { round: 5, track: 'Valencia', date: '2026-11-14', raceLength: '6h' },
      { round: 6, track: 'Silverstone', date: '2026-12-19', raceLength: '8h' },
    ],
  },
  {
    simgridId: 22872,
    slug: 'multiclass-mayhem-s3',
    game: 'LMU',
    classTag: 'LMP2 / LMGT3',
    formatTag: 'Multiclass',
    classes: ['LMP2', 'LMGT3'],
    title: 'SRA Multiclass Mayhem - LMU - Season 3',
    logo: '/badges/multiclass_mayhem_logo.png',
    concluded: true,
    raceFormat: '45-90 min race · 30 min practice (final 10 min drivers briefing) · 10 min solo qualifying',
    raceDays: 'Thursdays at 8:30 PM EDT',
    rulesBullets: [],
    discordLinks: [
      { label: 'Series Rules', url: 'https://discord.com/channels/915686674833498203/935279836396666930' },
      { label: 'Schedule', url: '/lmu/championships/multiclass-mayhem-s3/calendar' },
      { label: 'Registration', url: '/lmu/championships/multiclass-mayhem-s3/register' },
    ],
    resultsUrl: 'https://www.thesimgrid.com/championships/22872',
    resultsLabel: 'View on SimGrid',
    // Split 2 (ID 23700) is a separate championship — not wired yet
    schedule: [
      { round: 1, track: 'Fuji Classic', date: '2026-04-23T20:30:00', raceLength: '75 min' },
      { round: 2, track: 'Spa', date: '2026-04-30T20:30:00', raceLength: '60 min' },
      { round: 3, track: 'Brazil', date: '2026-05-07T20:30:00', raceLength: '45 min' },
      { round: 4, track: 'Le Mans', date: '2026-05-14T20:30:00', raceLength: '90 min' },
      { round: 5, track: 'Silverstone', date: '2026-05-21T20:30:00', raceLength: '60 min' },
      { round: 6, track: 'Qatar', date: '2026-06-04T20:30:00', raceLength: '60 min' },
      { round: 7, track: 'Algarve', date: '2026-06-11T20:30:00', raceLength: '45 min' },
      { round: 8, track: 'Barcelona', date: '2026-06-18T20:30:00', raceLength: '75 min' },
    ],
  },
  {
    simgridId: 25580,
    emperorChampionshipId: '3a2e4266-ff5f-4c5c-b575-2a268c75f7e7',
    slug: 'mx5-cup',
    game: 'AC Evo',
    classTag: 'MX-5',
    formatTag: 'Cup',
    classes: ['MX-5'],
    title: 'SRA MX5 Cup',
    logo: '/badges/SRA_MX5_Cup_logo_transparent.png',
    raceFormat: '30 min race · 20 min practice · 10 min qualifying',
    raceDays: 'Weekly at 9:00 PM EDT',
    rulesBullets: [
      'Points for pole position: 5 · Points for fastest lap: 5',
      'Practice server is live — search "SRA" in the AC Evo server browser: #SRAgg | Sim Racing Alliance | Main Server #1 | #SRAM1',
    ],
    discordLinks: [
      { label: 'Series Rules', url: '/about/rules' },
      { label: 'Schedule', url: '/acevo/championships/mx5-cup/calendar' },
      { label: 'Registration', url: '/acevo/championships/mx5-cup/register' },
    ],
    resultsUrl: '/acevo/championships/mx5-cup/standings',
    resultsLabel: 'View Standings',
    schedule: [
      { round: 1, track: 'Road Atlanta GP', date: '2026-06-29T21:00:00', raceLength: '30 min', emperorTrack: 'Road Atlanta,GP', emperorRawTrackName: 'Road Atlanta' },
      { round: 2, track: 'Sebring International Raceway GP', date: '2026-07-06T21:00:00', raceLength: '30 min', emperorTrack: 'Sebring International Raceway,GP', emperorRawTrackName: 'Sebring International Raceway' },
      { round: 3, track: 'Laguna Seca GP', date: '2026-07-13T21:00:00', raceLength: '30 min', emperorRawTrackName: 'Laguna Seca' },
      { round: 4, track: 'COTA National', date: '2026-07-20T21:00:00', raceLength: '30 min', emperorTrack: 'Circuit Of The Americas,National', emperorRawTrackName: 'Circuit Of The Americas' },
    ],
  },
];
