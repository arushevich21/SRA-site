import 'server-only';
import { unstable_cache } from 'next/cache';
import type { AccHotLapEntry } from '@sra/shared-types';
import type { ChampionshipContent } from '@/content/championships';
import { getChampionships, getChampionshipsDaily } from './championships-store';
import { getCurrentPrequalEvent } from './acc/prequal-store';
import { accTrackKeyForDisplay } from '@/content/sim-catalog';
import { ACC_PAST_SEASON_TRACKS } from '@/content/acc-past-season-tracks';
import {
  getAccTrackLeaderboard,
  getAccTracks,
  getAccTrackTopTimes,
  getAccTrackStats,
  toTrackSummary,
  toTrackTopEntry,
  type AccBoard,
} from './acc/tracks';
import type { TrackWithTopTimes } from '@/components/TrackList';
import { displaySeason, applySeasonFilter, isFrozenSeason } from './acc/seasons';
import { supabase } from './supabase';

// Endurance championships (formatTag "Endurance") feed the Hot Lap (Endurance)
// board; every other ACC championship feeds Hot Lap (Seasonal). Same per-round
// release toggle, routed by championship type.
export function isEnduranceChampionship(c: ChampionshipContent): boolean {
  return (c.formatTag ?? '').trim().toLowerCase() === 'endurance';
}

// The Seasonal hot-lap leaderboard: admin-released, per-round boards for the ACC
// (accsm1-7) championships. A round is shown only when its hotlap_released flag
// is set — that admin toggle IS the "is it live" gate (unreleased/upcoming
// rounds stay hidden by default). Scoped to ACC because only accsm1-7
// championships feed acc_hotlap_leaderboard.

export type SeasonalRoundBoard = {
  round: number;
  trackDisplay: string;
  trackKey: string;
  leaderboardByCarGroup: Record<string, AccHotLapEntry[]>;
};

export type SeasonalChampBoards = {
  slug: string;
  title: string;
  rounds: SeasonalRoundBoard[];
};

// Cheap checks for tab/nav visibility — no hot-lap queries, just the flags.
export async function hasSeasonalReleased(): Promise<boolean> {
  const champs = await getChampionships();
  return champs.some(
    (c) =>
      c.game === 'ACC' &&
      !isEnduranceChampionship(c) &&
      c.schedule.some((r) => r.hotlapReleased),
  );
}

// The Hot Lap (Endurance) tab shows once an endurance round is released OR an
// endurance pre-qualifying window has opened — the pre-qual board lives on
// that tab (see [sim]/leaderboards/endurance), so it must appear the moment
// pre-qual opens without an admin also flipping a round's release toggle.
// Only while that window is still open, though: getCurrentPrequalEvent
// returns the latest event that has ever opened, so without the closes_at
// check the tab outlived its event indefinitely (the Endurance Challenge's
// closed 2026-12-05 and the tab was still up). The board page itself stays
// reachable by URL after close.
export async function hasEnduranceReleased(load = getChampionships): Promise<boolean> {
  const champs = await load();
  const released = champs.some(
    (c) =>
      c.game === 'ACC' &&
      isEnduranceChampionship(c) &&
      c.schedule.some((r) => r.hotlapReleased),
  );
  if (released) return true;
  const prequal = await getCurrentPrequalEvent();
  return prequal !== null && Date.parse(prequal.closesAt) > Date.now();
}

// Full released boards, grouped by championship, for the Seasonal page.
// Endurance championships are excluded — they belong to Hot Lap (Endurance).
export async function getSeasonalBoards(): Promise<SeasonalChampBoards[]> {
  const champs = (await getChampionships()).filter(
    (c) => c.game === 'ACC' && !isEnduranceChampionship(c),
  );
  const out: SeasonalChampBoards[] = [];

  for (const champ of champs) {
    const released = champ.schedule.filter((r) => r.hotlapReleased);
    if (released.length === 0) continue;

    // The Seasonal board is a distinct board_scope from the all-time
    // (persistent) one, keyed by the season code the ingest writes. We derive
    // that from the championship's registrationSeason (e.g. 's19' → 'S19');
    // without it we can't pin the board, so skip rather than fall back to the
    // persistent board and silently mislabel all-time bests as this season's.
    const season = (champ.registrationSeason ?? '').toUpperCase();
    if (!season) {
      console.warn(
        `Seasonal hot-lap board skipped for "${champ.slug}": no registrationSeason to pin the seasonal board`,
      );
      continue;
    }
    const board: AccBoard = { scope: 'seasonal', season };

    const rounds: SeasonalRoundBoard[] = [];
    for (const r of released) {
      const trackKey = accTrackKeyForDisplay(r.track);
      if (!trackKey) continue; // custom/unmapped track — no board to pull
      // Unused anywhere in the app (confirmed — see codebase notes); kept
      // compiling against getAccTrackLeaderboard's paginated return shape by
      // re-bucketing page 1's entries back into the old grouped-by-class
      // shape this function's own (also unused) type still expects.
      const page1 = await getAccTrackLeaderboard(trackKey, board);
      const leaderboardByCarGroup: Record<string, AccHotLapEntry[]> = {};
      for (const entry of page1.entries) {
        (leaderboardByCarGroup[entry.carGroup] ??= []).push(entry);
      }
      rounds.push({
        round: r.round,
        trackDisplay: r.track,
        trackKey,
        leaderboardByCarGroup,
      });
    }

    if (rounds.length > 0) out.push({ slug: champ.slug, title: champ.title, rounds });
  }

  return out;
}

// ── Data-driven "browse by season" ────────────────────────────────────────────
// The seasonal leaderboards enumerate the seasons the ingest has written
// seasonal-scope rows for and render each as a Hot-Lap-style track list, with
// the newest season gated to admin-released rounds (getSeasonGate below).

// Season codes are 'S<n>' with an optional split suffix ('S14-2'). Sort
// numerically (newest first) so S18 > S9 — a plain string compare would put
// 'S9' above 'S18'. Splits sort after their base season ('S14-2' before 'S14'
// in descending order).
function seasonRank(s: string): [number, number] {
  const m = s.match(/^S(\d+)(?:-(\d+))?$/i);
  if (!m) return [-1, 0];
  return [Number(m[1]), m[2] ? Number(m[2]) : 0];
}
export function compareSeasonsDesc(a: string, b: string): number {
  const [am, asub] = seasonRank(a);
  const [bm, bsub] = seasonRank(b);
  return bm - am || bsub - asub || b.localeCompare(a);
}

// Distinct season codes present on the seasonal hot-lap board, newest first.
// Not filtered by is_wet — a season with only wet rows still counts (wet laps
// show on the board too, just without a reference-time badge). Cached below
// (getHotlapSeasons) — it used to page every seasonal row's season column,
// which was the main reason seasonal track pages loaded slowly.
export async function fetchHotlapSeasons(): Promise<string[]> {
  // One DISTINCT in the database (acc_hotlap_seasons, 20261111b) instead of
  // paging the season column of every seasonal row through PostgREST.
  const { data, error } = await supabase.rpc('acc_hotlap_seasons');
  // Throw, never return a partial/empty list: the caching callers would
  // store it as complete (production once served S7–S18 minus S10/S13 and
  // without S19 for weeks, 404ing /seasonal/S19). unstable_cache keeps
  // serving the last good entry when a refresh throws.
  if (error) {
    console.error('ACC seasonal season list lookup failed:', error);
    throw new Error(`ACC seasonal season list lookup failed: ${error.message}`);
  }
  const seasons = new Set((data as string[] | null ?? []).map((s) => displaySeason(s)));
  return [...seasons].sort(compareSeasonsDesc);
}

// Cached — the season list itself only changes when a season is added, so a
// 1hr window is a safe ceiling; no write path in this repo triggers a new
// season's first row, so there's no revalidateTag call site (unlike the
// per-track hotlap/hotstint caches). The 'acc-hotlap-seasons' tag is kept so
// it CAN be busted manually (e.g. from an admin action) if that ever changes.
export function getHotlapSeasons(): Promise<string[]> {
  return unstable_cache(fetchHotlapSeasons, ['acc-hotlap-seasons'], {
    revalidate: 3600,
    tags: ['acc-hotlap-seasons'],
  })();
}

// Whether the Seasonal tab should be shown at all: either an admin has released
// a per-round board, OR the ingest has written any seasonal-scope rows to
// browse. Historical seasons (S7–S18) make this true today even with no round
// released.
export async function hasSeasonalContent(): Promise<boolean> {
  if (await hasSeasonalReleased()) return true;
  // Cheap existence check — just "is there any seasonal row", not the full
  // distinct-season list (getHotlapSeasons pages the whole board and only runs
  // on the seasonal page itself).
  const { data, error } = await supabase
    .from('acc_hotlap_leaderboard')
    .select('track_key')
    .eq('board_scope', 'seasonal')
    .limit(1);
  if (error) {
    console.error('ACC seasonal existence check failed:', error);
    return false;
  }
  return (data ?? []).length > 0;
}

// The one season currently under admin reveal control — the newest ACC
// (non-endurance) season defined in content. For that season, only rounds an
// admin has flipped `hotlapReleased` on are visible on the seasonal
// leaderboards; every earlier season is shown in full straight from the DB.
// (See [[leaderboard-seasonal-release]].)
export type SeasonGate = { gatedSeason: string | null; releasedTrackKeys: Set<string> };

export async function getSeasonGate(load = getChampionships): Promise<SeasonGate> {
  const champs = (await load()).filter(
    (c) => c.game === 'ACC' && !isEnduranceChampionship(c) && (c.registrationSeason ?? '') !== '',
  );
  if (champs.length === 0) return { gatedSeason: null, releasedTrackKeys: new Set() };

  // Newest season = the live one under reveal control.
  const current = champs
    .slice()
    .sort((a, b) =>
      compareSeasonsDesc((a.registrationSeason ?? '').toUpperCase(), (b.registrationSeason ?? '').toUpperCase()),
    )[0];

  const gatedSeason = (current.registrationSeason ?? '').toUpperCase();
  const releasedTrackKeys = new Set<string>();
  for (const r of current.schedule) {
    if (!r.hotlapReleased) continue;
    const key = accTrackKeyForDisplay(r.track);
    if (key) releasedTrackKeys.add(key);
  }
  return { gatedSeason, releasedTrackKeys };
}

// A season's calendar, from the (non-endurance) ACC championship pinned to it,
// in round order. Only seasons run since the DB-backed championships landed
// have one (S19 onward); older seasons get null — see seasonTrackAllowList.
export async function getAccSeasonCalendar(season: string, load = getChampionships) {
  const champs = await load();
  const champ = champs.find(
    (c) =>
      c.game === 'ACC' &&
      !isEnduranceChampionship(c) &&
      (c.registrationSeason ?? '').toUpperCase() === season.toUpperCase() &&
      c.schedule.length > 0,
  );
  return champ ? [...champ.schedule].sort((a, b) => a.round - b.round) : null;
}

// The tracks a season's seasonal boards may show. Every other track that
// season (pre-season qualifying servers like S19's Zandvoort, a stray layout
// like S18's Nürburgring 24h) has rows on the board but was never a round:
//   • the live (gated) season: only rounds an admin has released;
//   • a season with a DB calendar: its rounds;
//   • S7–S18: content/acc-past-season-tracks.ts.
// null = no list known for this season, so show every track with rows.
export async function seasonTrackAllowList(season: string): Promise<Set<string> | null> {
  const s = season.toUpperCase();
  // A finished season's page is cached long-term, so don't cap it at 5 min.
  // The live season keeps the fresher read: it decides what's been released.
  const load = isFrozenSeason(s) ? getChampionshipsDaily : getChampionships;
  const gate = await getSeasonGate(load);
  if (s === gate.gatedSeason) return gate.releasedTrackKeys;
  const calendar = await getAccSeasonCalendar(s, load);
  if (calendar) {
    return new Set(calendar.map((r) => accTrackKeyForDisplay(r.track)).filter((k): k is string => k != null));
  }
  const past = ACC_PAST_SEASON_TRACKS[s];
  return past ? new Set(past) : null;
}

// Track keys that have seasonal rows for `season` on the given table, limited
// to the season's own tracks (seasonTrackAllowList). Shared by the hot-lap and hot-stint
// seasonal track lists.
//
// PostgREST has no DISTINCT, so this reads the `track_key` column of every
// matching row and de-dupes client-side — and it MUST page through them. A
// single un-ranged request is capped at 1000 rows (Supabase's default
// max-rows), and a full season is well past that (S16: ~2,100 hot-lap rows,
// ~1,900 hot-stint rows). With no ORDER BY the capped slice is arbitrary, so
// whole tracks silently vanished from the season's track list even though
// their per-track boards loaded fine when hit by URL (S16 lost 6 of 11 hot-lap
// tracks and 4 of 12 hot-stint tracks this way). Same shape as
// fetchHotlapSeasons above — including the explicit ORDER BY over the PK,
// without which PostgREST's page boundaries aren't stable between requests
// and rows can be skipped or double-counted across pages.
export async function seasonalTrackKeys(
  table: 'acc_hotlap_leaderboard' | 'acc_hotstint_leaderboard',
  season: string,
  extraEq: Record<string, string | boolean> = {},
): Promise<string[]> {
  const fetchKeys = async (): Promise<string[] | null> => {
    const keys = new Set<string>();
    const page = 1000;
    for (let from = 0; ; from += page) {
      let query = supabase
        .from(table)
        .select('track_key')
        .eq('board_scope', 'seasonal');
      for (const [col, val] of Object.entries(extraEq)) query = query.eq(col, val);
      query = applySeasonFilter(query, season);
      const { data, error } = await query
        .order('track_key')
        .order('car_model_id')
        .order('steam_id')
        .order('is_wet')
        .range(from, from + page - 1);
      if (error) {
        console.error(`ACC seasonal track-key lookup failed for "${season}" on ${table}:`, error);
        return null;
      }
      if (!data || data.length === 0) break;
      for (const r of data) keys.add(r.track_key as string);
      if (data.length < page) break;
    }
    return [...keys];
  };

  const [fetched, allowed] = await Promise.all([fetchKeys(), seasonTrackAllowList(season)]);
  if (fetched === null) return [];
  return allowed ? fetched.filter((k) => allowed.has(k)) : fetched;
}

// Whether any row exists for this track/season (on the given table) with
// is_wet=true — i.e. whether that round was run in the wet. Used to suffix
// " (Wet)" onto the track name while browsing a season (see AccBoard's
// comment in acc/tracks.ts for why is_wet isn't otherwise a board dimension —
// wet and dry laps share the same board and this is purely a display label,
// not a board split). Shared by the hot-lap and hot-stint seasonal views.
async function fetchWetSessionRows(
  table: 'acc_hotlap_leaderboard' | 'acc_hotstint_leaderboard',
  trackKey: string,
  season: string,
  extraEq: Record<string, string | boolean>,
): Promise<boolean> {
  let query = supabase
    .from(table)
    .select('track_key', { head: true, count: 'exact' })
    .eq('board_scope', 'seasonal')
    .eq('track_key', trackKey)
    .eq('is_wet', true);
  for (const [col, val] of Object.entries(extraEq)) query = query.eq(col, val);
  query = applySeasonFilter(query, season);

  const { count, error } = await query;
  if (error) {
    console.error(`Wet-session check failed for "${trackKey}"/"${season}" on ${table}:`, error);
    return false;
  }
  return (count ?? 0) > 0;
}

// Cached, tagged the same as the matching leaderboard board (acc-hotlap:/
// acc-hotstint:<trackKey> — see tracks.ts/hotstint.ts) so a new lap/stint
// posted for this track busts this alongside the board itself, rather than
// this staying stale for up to the 300s window on its own.
//
// `uncached: true` reads Supabase directly, for frozen-season renders: those
// pages are rendered once and cached indefinitely, and a 300s unstable_cache
// entry encountered during that render would cap the whole route's lifetime
// at 300s (see isFrozenSeason in acc/seasons.ts).
export function hasWetSessionRows(
  table: 'acc_hotlap_leaderboard' | 'acc_hotstint_leaderboard',
  trackKey: string,
  season: string,
  extraEq: Record<string, string | boolean> = {},
  opts: { uncached?: boolean } = {},
): Promise<boolean> {
  if (opts.uncached) return fetchWetSessionRows(table, trackKey, season, extraEq);
  const tag = table === 'acc_hotlap_leaderboard' ? `acc-hotlap:${trackKey}` : `acc-hotstint:${trackKey}`;
  return unstable_cache(fetchWetSessionRows, ['acc-wet-session-rows'], {
    revalidate: 300,
    tags: [tag],
  })(table, trackKey, season, extraEq);
}

// Hot-lap seasonal track list, shaped exactly like the Hot Lap index
// (TrackWithTopTimes) so it renders through the same TrackList card component.
// Top-3 and counts are pinned to (seasonal, season); a track run in the wet
// gets " (Wet)" appended to its displayed name (see hasWetSessionRows).
export async function getSeasonHotlapTrackList(
  season: string,
  opts: { uncached?: boolean } = {},
): Promise<TrackWithTopTimes[]> {
  if (!season) return [];
  const board: AccBoard = { scope: 'seasonal', season };

  const [keys, tracks] = await Promise.all([
    seasonalTrackKeys('acc_hotlap_leaderboard', season),
    getAccTracks(),
  ]);

  const metaByKey = new Map(tracks.map((t) => [t.trackKey, t]));
  const sorted = keys.sort((a, b) =>
    (metaByKey.get(a)?.displayName ?? a).localeCompare(metaByKey.get(b)?.displayName ?? b),
  );

  return Promise.all(
    sorted.map(async (key) => {
      const meta = metaByKey.get(key);
      const [topTimes, stats, isWet] = await Promise.all([
        getAccTrackTopTimes(key, 3, board),
        getAccTrackStats(key, board),
        hasWetSessionRows('acc_hotlap_leaderboard', key, season, {}, opts),
      ]);
      const summary = meta
        ? toTrackSummary(meta)
        : { trackKey: key, displayName: key, splashArtUrl: null, country: null, location: null, mapUrl: null };
      return {
        ...summary,
        displayName: isWet ? `${summary.displayName} (Wet)` : summary.displayName,
        topTimes: topTimes.map(toTrackTopEntry),
        ...stats,
      };
    }),
  );
}
