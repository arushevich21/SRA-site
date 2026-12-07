// Key into calendar_events.slug for the Hot Stint Qualifying countdown shown
// on the Hot Stint Qualifying and #Jagoff pages — the actual date lives in
// the DB (admin-editable via /admin/calendar-events), not here. See
// supabase/migrations/20260827b_calendar_events_slug.sql for why slug exists
// at all: it's only needed for rows code looks up directly, as opposed to
// calendar_events rows that only ever render on the calendar grid.
export const HOT_STINT_QUALIFYING_DEADLINE_SLUG = 'acc-hot-stint-qualifying-deadline';

// The classification track for each season, keyed by classification.season.
// Only a fallback: once the first qualifying stint lands, the page takes the
// track from the stint rows themselves. This exists so the Hot Stint
// Qualifying page can show the track header (hero art, map, details) from the
// moment the window opens, before anyone has set a time. Add next season's
// track here when its classification window is announced.
export const CLASSIFICATION_TRACK_BY_SEASON: Record<number, string> = {
  19: 'zandvoort',
  20: 'hungaroring',
};
