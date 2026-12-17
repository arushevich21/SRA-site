import Link from 'next/link';
import { requireAdmin } from '@/lib/require-admin';
import { accCarModelName } from '@sra/domain';
import { supabase } from '@/lib/supabase';
import { getChampionships } from '@/lib/championships-store';
import RegistrationsAdmin, {
  type AdminCandidate,
  type AdminChampionship,
  type AdminTeam,
} from './RegistrationsAdmin';

export const dynamic = 'force-dynamic';

// Endurance championships (formatTag "Endurance") group by admin-set class;
// everything else groups by Division 1–4. See registration-division-vs-class.
function isEnduranceChampionship(formatTag: string | undefined): boolean {
  return (formatTag ?? '').trim().toLowerCase() === 'endurance';
}

// Supabase FK-join inference — cast via `as unknown as`.
type RawMemberJoin = {
  driver_id: string;
  drivers: {
    display_name: string | null;
    steam_id: string | null;
    discord_id: string | null;
    tier: string | null;
    division_id: number | null;
    divisions: { name: string } | null;
  } | null;
};
type RawTeamJoin = {
  id: string;
  team_id: string | null;
  car_model_id: number | null;
  division_id: number | null;
  entry_class: string | null;
  status: string;
  waitlist_position: number | null;
  teams: { name: string } | { name: string }[] | null;
  divisions: { name: string } | { name: string }[] | null;
  registration_drivers: RawMemberJoin[] | null;
};

// A to-one FK join comes back as an object or a single-element array depending
// on how PostgREST infers the relationship; normalise both.
function one<T>(rel: T | T[] | null): T | null {
  return Array.isArray(rel) ? (rel[0] ?? null) : rel;
}

// Reads every row of a query, a page at a time: PostgREST caps one request
// at 1000 rows, and drivers alone is past that. `order` must be a unique key
// so page boundaries are stable between requests.
async function selectAll<T>(
  build: (from: number, to: number) => PromiseLike<{ data: T[] | null; error: { message: string } | null }>,
): Promise<T[]> {
  const out: T[] = [];
  const page = 1000;
  for (let from = 0; ; from += page) {
    const { data, error } = await build(from, from + page - 1);
    if (error) throw new Error(error.message);
    out.push(...(data ?? []));
    if (!data || data.length < page) break;
  }
  return out;
}

type RawDriver = {
  id: string;
  display_name: string | null;
  steam_id: string | null;
  division_id: number | null;
  tier: string | null;
};

export default async function AdminRegistrationsPage() {
  // Defense in depth: gate at page render AND every server action.
  await requireAdmin();

  // Every championship that accepts team registration — managed here whether or
  // not sign-ups are currently open (admins curate before open and after close).
  const champs = (await getChampionships()).filter(
    (c) => c.registrationKey && c.registrationSeason && c.maxTeamSize,
  );

  // Every driver, loaded once and only if some team has a spot to fill —
  // the "Add driver" picker's pool (see candidatesFor below).
  let allDrivers: RawDriver[] | null = null;
  const loadDrivers = async () =>
    (allDrivers ??= await selectAll<RawDriver>((from, to) =>
      supabase
        .from('drivers')
        .select('id, display_name, steam_id, division_id, tier')
        .order('id')
        .range(from, to),
    ));

  const championships: AdminChampionship[] = [];
  for (const champ of champs) {
    // registrations / registration_drivers — the tables register_entry()
    // actually writes. This page read team_registrations / team_members until
    // 2026-08-26, which have held zero rows since 20260814d-f, so it listed
    // nothing for every championship (and its actions no-oped against them).
    //
    // Waitlisted entries are included here, unlike the public entry list: the
    // whole point of this page is for an admin to see and act on them.
    const { data: rawTeams } = await supabase
      .from('registrations')
      .select(
        'id, team_id, car_model_id, division_id, entry_class, status, waitlist_position, teams(name), divisions(name), registration_drivers(driver_id, drivers(display_name, steam_id, discord_id, tier, division_id, divisions(name)))',
      )
      .eq('championship_key', champ.registrationKey!)
      .eq('season', champ.registrationSeason!)
      .order('status')
      .order('waitlist_position', { nullsFirst: true });

    // One registrations row is one CAR. A car-per-driver championship (GT3
    // Team Series, championships.shared_car = false — see 20260915) holds a
    // team as N rows sharing team_id, one driver each; a shared-car one as a
    // single row. Admins think in teams, so fold rows by team_id. Status is
    // per row (a promote-from-waitlist acts on one car), so a team whose cars
    // disagree is split into a confirmed team and a waitlisted one rather
    // than hidden behind a single label.
    const teamsByKey = new Map<string, AdminTeam>();
    for (const r of (rawTeams ?? []) as unknown as RawTeamJoin[]) {
      const status = r.status === 'waitlisted' ? 'waitlisted' : 'confirmed';
      const key = `${r.team_id ?? r.id}:${status}`;
      const members = (r.registration_drivers ?? []).map((m) => ({
        registration_id: r.id,
        driver_id: m.driver_id,
        display_name: m.drivers?.display_name ?? null,
        steam_id: m.drivers?.steam_id ?? null,
        discord_id: m.drivers?.discord_id ?? null,
        tier: (m.drivers?.tier ?? null) as 'gold' | 'silver' | null,
        divisionName:
          one(m.drivers?.divisions ?? null)?.name ??
          (m.drivers?.division_id != null
            ? `Division ${m.drivers.division_id}`
            : null),
      }));
      const existing = teamsByKey.get(key);
      if (existing) {
        existing.registrationIds.push(r.id);
        existing.members.push(...members);
        // Lowest position wins — that's where the team as a whole sits.
        if (
          r.waitlist_position != null &&
          (existing.waitlistPosition == null || r.waitlist_position < existing.waitlistPosition)
        ) {
          existing.waitlistPosition = r.waitlist_position;
        }
        continue;
      }
      teamsByKey.set(key, {
        id: key,
        teamId: r.team_id ?? r.id,
        registrationIds: [r.id],
        team_name: one(r.teams)?.name ?? 'Unnamed Team',
        car:
          (r.car_model_id != null ? accCarModelName(r.car_model_id) : null) ??
          'Unknown Car',
        division_id: r.division_id,
        division_name:
          one(r.divisions)?.name ??
          (r.division_id != null ? `Division ${r.division_id}` : null),
        entryClass: r.entry_class,
        status,
        waitlistPosition: r.waitlist_position,
        members,
      });
    }
    const teams: AdminTeam[] = [...teamsByKey.values()];

    // "Add driver" pool: drivers not already on an entry for this event
    // (registration_drivers_one_claim_per_event). Division filtering happens
    // per team in the picker; admin_add_team_driver() re-checks everything.
    let candidates: AdminCandidate[] = [];
    if (teams.some((t) => t.members.length < champ.maxTeamSize!)) {
      const claimed = await selectAll<{ driver_id: string }>((from, to) =>
        supabase
          .from('registration_drivers')
          .select('driver_id')
          .eq('championship_key', champ.registrationKey!)
          .eq('season', champ.registrationSeason!)
          .order('driver_id')
          .range(from, to),
      );
      const claimedIds = new Set(claimed.map((c) => c.driver_id));
      candidates = (await loadDrivers())
        .filter((d) => !claimedIds.has(d.id))
        .map((d) => ({
          id: d.id,
          display_name: d.display_name,
          steam_id: d.steam_id,
          division_id: d.division_id,
          tier: (d.tier ?? null) as 'gold' | 'silver' | null,
        }))
        .sort((a, b) => (a.display_name ?? '').localeCompare(b.display_name ?? ''));
    }

    championships.push({
      key: champ.registrationKey!,
      season: champ.registrationSeason!,
      title: champ.title,
      maxTeamSize: champ.maxTeamSize!,
      maxRegistrations: champ.maxRegistrations ?? null,
      sharedCar: champ.sharedCar ?? false,
      registrationOpen: Boolean(champ.registrationOpen),
      grouping: isEnduranceChampionship(champ.formatTag)
        ? 'class'
        // An ungraded championship has no divisions to group by; everything
        // lands in one list. See championships.requires_division.
        : champ.requiresDivision === false
          ? 'none'
          : 'division',
      teams,
      candidates,
    });
  }

  return (
    <Shell>
      {championships.length === 0 ? (
        <div className="border border-line/50 bg-carbon-2 px-8 py-12 text-center">
          <p className="font-mono text-[13px] tracking-[.2em] uppercase text-txt-3">
            No championships accept registration yet
          </p>
        </div>
      ) : (
        <RegistrationsAdmin championships={championships} />
      )}
    </Shell>
  );
}

function Shell({ children }: { children: React.ReactNode }) {
  return (
    <section className="max-w-[1400px] mx-auto px-7 pt-14 pb-24">
      <Link
        href="/admin"
        className="inline-flex items-center gap-2 font-mono text-[11px] tracking-[.2em] uppercase text-txt-3 hover:text-gold transition-colors mb-5"
      >
        ← Go back
      </Link>
      <span className="block font-mono text-[15px] tracking-[.3em] uppercase text-gold mb-5">
        — Admin
      </span>
      <h1 className="font-display font-black text-[clamp(36px,5vw,56px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-10">
        Registrations
      </h1>
      {children}
    </section>
  );
}
