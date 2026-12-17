import { type ReactNode } from 'react';
import Link from 'next/link';
import { accCarModelName } from '@sra/domain';
import { createSupabaseServerClient } from '@/lib/supabase-server';
import { supabase as adminClient } from '@/lib/supabase';
import type { ChampionshipContent, ScheduleRound } from '@/content/championships';
import type { SimConfig } from '@/content/sims';
import { eventInstant, eventDateTimeParts, hasEventTime, EVENT_SOURCE_TIMEZONE } from '@/lib/event-time';
import { resolveCarLogo } from '@/lib/acc/manufacturer-logo';
import RegisterForm from './RegisterForm';
import CurrentTeam, { type NextRoundInfo } from './CurrentTeam';
import TeamList, { type Team } from './TeamList';
import { DivisionCapacity } from '@/components/DivisionCapacity';
import { buildDivisionCapacity } from '@/lib/division-capacity';
import { UnregisteredDrivers } from '@/components/UnregisteredDrivers';
import { buildUnregisteredByDivision, type RosterDriver } from '@/lib/unregistered-drivers';
import { bareDriverName } from '@/lib/driver-display-name';
import { isWithdrawWindow } from '@/lib/championship-status';

// Supabase FK join inference — cast via as unknown as
type RawMemberJoin = {
  driver_id: string;
  drivers: { display_name: string | null; tier: string | null; is_sralien: boolean | null } | null;
};
type RawRegistrationJoin = {
  id: string;
  team_id: string | null;
  status: 'confirmed' | 'waitlisted';
  car_model_id: number | null;
  division_id: number | null;
  teams: { name: string } | { name: string }[] | null;
  divisions: { name: string } | { name: string }[] | null;
  registration_drivers: RawMemberJoin[] | null;
};

function one<T>(rel: T | T[] | null): T | null {
  return Array.isArray(rel) ? (rel[0] ?? null) : rel;
}

// Sort key for a schedule entry — the real instant for a timed entry,
// midnight UTC of the authored calendar date for a date-only one (good
// enough for ordering "which round is next"; event-time.ts's DST-aware
// instant is reserved for entries that actually carry a time).
function roundSortKey(date: string): number {
  if (hasEventTime(date)) return eventInstant(date);
  const [y, m, d] = date.split('-').map(Number);
  return Date.UTC(y, m - 1, d);
}

// The soonest not-yet-happened round on the schedule, or null if every round
// is undated or already past — CurrentTeam simply omits the panel then
// rather than showing a stale or empty one.
function findNextRound(schedule: ScheduleRound[]): ScheduleRound | null {
  const now = Date.now();
  return (
    schedule
      .filter((r): r is ScheduleRound & { date: string } => r.date != null)
      .map((r) => ({ round: r, key: roundSortKey(r.date) }))
      .filter((r) => r.key >= now)
      .sort((a, b) => a.key - b.key)[0]?.round ?? null
  );
}

function toNextRoundInfo(round: ScheduleRound): NextRoundInfo {
  const { date, time } = eventDateTimeParts(round.date, EVENT_SOURCE_TIMEZONE);
  return { round: round.round, track: round.track, raceLength: round.raceLength, date, time };
}

export async function RegisterBody({
  champ,
  sim,
  simSlug,
  withdrawOnly = false,
}: {
  champ: ChampionshipContent | undefined;
  sim: SimConfig;
  simSlug: string;
  // Sign-ups are closed but the signed-in driver holds a claim (see page.tsx):
  // show their entry with Withdraw only — no form, no car/name edits.
  withdrawOnly?: boolean;
}) {
  if (
    !champ?.registrationKey ||
    (!champ.registrationOpen && !withdrawOnly) ||
    !champ.registrationSeason ||
    !champ.maxTeamSize ||
    !champ.allowedCars
  ) {
    // Closed but still running (isWithdrawWindow) AND people have entered:
    // not "coming soon" — and an entered driver who isn't signed in needs to
    // know where to withdraw. isWithdrawWindow alone can't tell "closed" from
    // "not opened yet" (both are registration_open = false), so an event with
    // no entries at all still reads as coming soon.
    const closedWithEntries =
      champ != null &&
      isWithdrawWindow(champ) &&
      ((
        await adminClient
          .from('registrations')
          .select('id', { count: 'exact', head: true })
          .eq('championship_key', champ.registrationKey!)
          .eq('season', champ.registrationSeason!)
      ).count ?? 0) > 0;
    if (champ && closedWithEntries) {
      return (
        <div className="max-w-[560px] border border-line bg-panel px-7 py-8">
          <p className="font-mono text-[15px] tracking-[.3em] uppercase text-gold mb-4">
            Registration Closed
          </p>
          <p className="font-sans text-[15px] text-txt-2 leading-relaxed">
            Sign-ups for {champ.title} are closed. Entered and can&apos;t make
            it? Sign in with the account you registered with to withdraw.
          </p>
          <Link
            href="/auth/login"
            className="inline-block mt-6 font-mono text-[11px] tracking-[.2em] uppercase text-gold hover:text-gold-soft transition-colors"
          >
            Sign in →
          </Link>
        </div>
      );
    }
    return (
      <div className="max-w-[560px] border border-line bg-panel px-7 py-8">
        <p className="font-mono text-[15px] tracking-[.3em] uppercase text-gold mb-4">
          Coming Soon
        </p>
        <p className="font-sans text-[15px] text-txt-2 leading-relaxed">
          Team registration for {champ?.title ?? sim.displayName} isn&apos;t
          open yet. Join our Discord to get notified the moment sign-ups go
          live.
        </p>
        <a
          href="https://discord.gg/SimRacingAlliance"
          target="_blank"
          rel="noopener noreferrer"
          className="inline-block mt-6 font-mono text-[11px] tracking-[.2em] uppercase text-gold hover:text-gold-soft transition-colors"
        >
          Join Discord →
        </a>
      </div>
    );
  }

  // ── Fetch everything that doesn't depend on anything else, in parallel ────
  // These used to run one after another — six Supabase round trips stacked
  // before the first byte of the page. None needs another's result, so they
  // go out together. `divisions` is one query shared by the capacity and
  // still-to-register sections (it used to be fetched twice).
  //
  // Only a graded series has divisions or a roster to be missing from; a
  // single-grid event (LIAW) skips both queries.
  const graded = champ.requiresDivision !== false;
  const [
    { data: rawRegistrations },
    { data: claimedRows },
    { data: divisionRows },
    { data: gradedRows },
    {
      data: { user },
    },
  ] = await Promise.all([
    // ── Public: the confirmed entry list (no auth needed) ──────────────────
    // registrations/registration_drivers, not team_registrations/team_members —
    // registration_drivers is authoritative for "who is in this car for this
    // event" (see supabase/migrations/20260814d-f). Fetched at every status:
    // waitlisted entries are kept OUT of the public entry list below (they
    // aren't "in" the event yet), but the signed-in driver's own waitlisted
    // entry must still be found so they can see it and withdraw from it.
    adminClient
      .from('registrations')
      .select(
        'id, team_id, status, car_model_id, division_id, teams(name), divisions(name), registration_drivers(driver_id, drivers(display_name, tier, is_sralien))',
      )
      .eq('championship_key', champ.registrationKey)
      .eq('season', champ.registrationSeason)
      .order('id'),
    // Every driver already CLAIMED for this event, confirmed or waitlisted —
    // register_entry()'s unique constraint blocks a second claim regardless of
    // status, so a waitlisted driver must not appear as "available" here
    // either. Queried directly against registration_drivers (denormalized
    // championship_key/season, see 20260814d), not derived from the
    // confirmed-only entry list above, specifically to include waitlisted
    // claims the public entry list itself doesn't show.
    adminClient
      .from('registration_drivers')
      .select('driver_id')
      .eq('championship_key', champ.registrationKey)
      .eq('season', champ.registrationSeason),
    graded
      ? adminClient.from('divisions').select('id, name').order('id')
      : Promise.resolve({ data: null }),
    graded
      ? adminClient
          .from('drivers')
          .select('id, display_name, division_id, tier, is_sralien')
          .not('division_id', 'is', null)
      : Promise.resolve({ data: null }),
    createSupabaseServerClient().then((supabase) => supabase.auth.getUser()),
  ]);
  const divisions = (divisionRows ?? []) as { id: number; name: string }[];

  // One registrations row is one CAR. On a car-per-driver championship (GT3
  // Team Series — championships.shared_car = false, see 20260915) a team is
  // N rows sharing a team_id with one driver each; on a shared-car one
  // (Endurance) it is a single row with N drivers. TeamList/CurrentTeam think
  // in teams, so fold rows by team_id here — a shared-car row folds to
  // itself, so both shapes come out the same.
  //
  // Confirmed and waitlisted rows fold into separate maps: a team registers
  // atomically (every car confirmed or every car waitlisted together, see
  // 20260915), so a team never straddles the two. Only `teamsById` is public.
  const teamsById = new Map<string, Team>();
  const waitlistedById = new Map<string, Team>();
  // Cars per team — with members.length this tells the withdraw dialog which
  // shape it's in (shared car: 1 row, N drivers; car-per-driver: N rows).
  const carCountByTeam = new Map<string, number>();
  for (const r of (rawRegistrations ?? []) as unknown as RawRegistrationJoin[]) {
    // team_id is nullable in the schema; register_entry() always sets it, but
    // a stray null must not collapse every such row into one "team".
    const key = r.team_id ?? r.id;
    carCountByTeam.set(key, (carCountByTeam.get(key) ?? 0) + 1);
    const target = r.status === 'waitlisted' ? waitlistedById : teamsById;
    const members = (r.registration_drivers ?? []).map((m) => ({
      driver_id: m.driver_id,
      // Name only — the ┊number suffix is dropped for the entry list and
      // CurrentTeam; the number is on the driver's own tier badge context
      // and the ACCSM grid, not needed here.
      display_name: m.drivers?.display_name ? bareDriverName(m.drivers.display_name) : null,
      tier: (m.drivers?.tier ?? null) as 'gold' | 'silver' | null,
      is_sralien: m.drivers?.is_sralien ?? false,
    }));
    const existing = target.get(key);
    if (existing) {
      existing.members.push(...members);
      continue;
    }
    target.set(key, {
      id: key,
      team_name: one(r.teams)?.name ?? 'Unnamed Team',
      car: (r.car_model_id != null ? accCarModelName(r.car_model_id) : null) ?? 'Unknown Car',
      carModelId: r.car_model_id,
      ...resolveCarLogo(r.car_model_id),
      division_id: r.division_id,
      // NULL division => ungraded entry; no name to fall back to.
      division_name:
        r.division_id == null
          ? null
          : (one(r.divisions)?.name ?? `Division ${r.division_id}`),
      members,
    });
  }
  const teams: Team[] = [...teamsById.values()];

  // ── Per-division driver counts ────────────────────────────────────────────
  // Advisory only (see 20260914c): registration is never blocked at the cap.
  // Counts DRIVERS, not entries — a team is up to two of them, and the pit-box
  // ceiling this exists for is measured in cars on the grid.
  //
  // Only meaningful for a graded series; a single-grid event (LIAW) has no
  // divisions to break down and renders nothing.
  const divisionCapacity =
    graded && champ.divisionDriverCap != null
      ? buildDivisionCapacity(
          teams.map((t) => ({ divisionId: t.division_id, driverCount: t.members.length })),
          divisions,
          champ.divisionDriverCap ?? null,
        )
      : [];

  const takenSet = new Set((claimedRows ?? []).map((r) => r.driver_id as string));

  // ── Still to register, per division ───────────────────────────────────────
  // The graded roster (every driver with a division) minus takenSet. Same
  // claim set as the teammate picker, so a driver is never both "available"
  // there and "registered" here. Graded series only — an ungraded event has
  // no roster to be missing from.
  const roster: RosterDriver[] = ((gradedRows ?? []) as {
    id: string;
    display_name: string | null;
    division_id: number | null;
    tier: 'gold' | 'silver' | null;
    is_sralien: boolean | null;
  }[]).map((d) => ({
    id: d.id,
    displayName: d.display_name ? bareDriverName(d.display_name) : null,
    divisionId: d.division_id,
    tier: d.tier,
    isSralien: d.is_sralien ?? false,
  }));
  const unregisteredByDivision = graded
    ? buildUnregisteredByDivision(roster, takenSet, divisions)
    : [];

  // ── Auth ───────────────────────────────────────────────────────────────────
  // `user` was resolved in the parallel batch above.
  let userSection: ReactNode;
  // Captured inside the branch below (only known once we've resolved a
  // driver record) and read afterward by TeamList's "mine" row highlight —
  // undefined for a signed-out viewer or one with no driver record, which
  // simply never matches any entry-list row.
  let currentDriverId: string | undefined;

  if (!user) {
    userSection = (
      <div className="max-w-[480px]">
        <p className="font-mono text-[13px] text-txt-2 mb-6">
          Sign in with Discord to register your team.
        </p>
        <Link href="/auth/login" className="nav-signin inline-block">
          <span style={{ display: 'inline-block', transform: 'skewX(9deg)' }}>
            Sign In with Discord
          </span>
        </Link>
      </div>
    );
  } else {
    const { data: driver } = await adminClient
      .from('drivers')
      .select('id, display_name, division_id, allow_gt3_team_series_solo_registration')
      .eq('user_id', user.id)
      .maybeSingle();
    currentDriverId = driver?.id;

    // Divisions are a GT3 Team Series concept. A championship that doesn't
    // grade its entries (League in a Week and friends) has one grid, so an
    // ungraded driver is a perfectly valid registrant — gating them out was
    // locking everyone outside the team series out of every event.
    const requiresDivision = champ.requiresDivision !== false;

    // No drivers row at all is a different problem from being ungraded, and it
    // blocks registration for EVERY championship — register_entry() would
    // raise DRIVER_NOT_FOUND. Previously `!driver?.division_id` conflated the
    // two; now that the division half is conditional, this needs saying
    // separately or an account with no driver record would fall through to the
    // form and crash on driver.id.
    if (!driver) {
      userSection = (
        <div className="max-w-[480px] border border-line bg-panel px-6 py-5">
          <p className="font-mono text-[11px] tracking-[.3em] uppercase text-gold-deep mb-3">
            Driver Record Missing
          </p>
          <p className="font-mono text-[13px] text-txt-2 leading-relaxed">
            We couldn&apos;t find a driver profile for your account. Ping an
            admin in the #admin-help channel and they&apos;ll get you sorted.
          </p>
          <a
            href="https://discord.com/channels/915686674833498203/1012438472189026404"
            target="_blank"
            rel="noopener noreferrer"
            className="inline-block mt-4 font-mono text-[11px] tracking-[.2em] uppercase text-gold hover:text-gold-soft transition-colors"
          >
            Open #admin-help →
          </a>
          <p className="font-mono text-[11px] text-txt-3 mt-3">
            Signed in as <span className="text-txt">{user.email}</span>
          </p>
        </div>
      );
    } else if (requiresDivision && !driver.division_id) {
      userSection = (
        <div className="max-w-[480px] border border-line bg-panel px-6 py-5">
          <p className="font-mono text-[11px] tracking-[.3em] uppercase text-gold-deep mb-3">
            Division Required
          </p>
          <p className="font-mono text-[13px] text-txt-2 leading-relaxed">
            You need a division assigned before registering. Ping an admin in
            the #admin-help channel and they&apos;ll get you sorted.
          </p>
          <a
            href="https://discord.com/channels/915686674833498203/1012438472189026404"
            target="_blank"
            rel="noopener noreferrer"
            className="inline-block mt-4 font-mono text-[11px] tracking-[.2em] uppercase text-gold hover:text-gold-soft transition-colors"
          >
            Open #admin-help →
          </a>
          <p className="font-mono text-[11px] text-txt-3 mt-3">
            Signed in as{' '}
            <span className="text-txt">
              {driver?.display_name ?? user.email}
            </span>
          </p>
        </div>
      );
    } else {
      // The driver's own entry, confirmed or waitlisted. A waitlisted
      // registrant used to fall through to the form (and hit
      // DRIVER_ALREADY_CLAIMED on submit) with no way to see or leave the
      // entry they were holding.
      const isMine = (t: Team) => t.members.some((m) => m.driver_id === driver.id);
      const myConfirmed = teams.find(isMine);
      const myTeam = myConfirmed ?? [...waitlistedById.values()].find(isMine);

      if (myTeam) {
        const nextRound = findNextRound(champ.schedule);
        userSection = (
          <CurrentTeam
            teamId={myTeam.id}
            teamName={myTeam.team_name}
            car={myTeam.car}
            carModelId={myTeam.carModelId}
            manufacturerIconName={myTeam.manufacturerIconName}
            manufacturerLogoUrl={myTeam.manufacturerLogoUrl}
            divisionId={myTeam.division_id}
            divisionName={myTeam.division_name}
            members={myTeam.members}
            currentDriverId={driver.id}
            currentDriverName={driver.display_name}
            simSlug={simSlug}
            maxTeamSize={champ.maxTeamSize}
            championshipKey={champ.registrationKey}
            season={champ.registrationSeason}
            allowedCars={champ.allowedCars}
            nextRound={nextRound ? toNextRoundInfo(nextRound) : null}
            registrationOpen={champ.registrationOpen === true}
            waitlisted={!myConfirmed}
            sharesCar={(carCountByTeam.get(myTeam.id) ?? 1) < myTeam.members.length}
          />
        );
      } else if (withdrawOnly) {
        // page.tsx only picks a closed championship when this driver holds a
        // claim in it, so this is a race (they withdrew in another tab) —
        // say so rather than offering a form for a closed event.
        userSection = (
          <div className="max-w-[480px] border border-line bg-panel px-6 py-5">
            <p className="font-mono text-[11px] tracking-[.3em] uppercase text-gold-deep mb-3">
              Registration Closed
            </p>
            <p className="font-mono text-[13px] text-txt-2 leading-relaxed">
              You&apos;re not entered in this event.
            </p>
          </div>
        );
      } else {
        // Teammate pool. Same-division only where divisions exist —
        // register_entry() enforces DIVISION_MISMATCH there, so offering
        // anyone else would just produce a rejected submit. Where they don't,
        // every driver is eligible and the filter would wrongly exclude
        // ungraded ones (division_id NULL matches no `.eq`).
        //
        // Only reached when maxTeamSize > 1; a solo championship never renders
        // a teammate picker.
        //
        // Only drivers who have signed in to this site (drivers.user_id set by
        // Discord OAuth). The drivers table also holds ~2,400 rows pre-seeded
        // from the old members list who have never logged in — they can't see
        // the entry, withdraw, or fix their own details, so they shouldn't be
        // pickable. This also keeps an ungraded event's pool under PostgREST's
        // 1,000-row cap, which previously cut the list off alphabetically.
        let teammateQuery = adminClient
          .from('drivers')
          .select('id, display_name, tier, division_id, is_sralien')
          .neq('id', driver.id)
          .not('user_id', 'is', null);

        if (requiresDivision) {
          teammateQuery = teammateQuery.eq('division_id', driver.division_id);
        }

        const { data: divisionDrivers } = await teammateQuery.order(
          'display_name',
          { nullsFirst: false },
        );

        const availableDrivers = (
          (divisionDrivers ?? []) as {
            id: string;
            display_name: string | null;
            tier: 'gold' | 'silver' | null;
            division_id: number | null;
            is_sralien: boolean | null;
          }[]
        ).filter((d) => !takenSet.has(d.id));

        userSection = (
          <>
            <div className="mb-8">
              <p className="font-mono text-[12px] text-txt-3">
                Registering as{' '}
                <span className="text-txt">
                  {driver.display_name ?? user.email}
                </span>
                {' · '}
                <Link
                  href="/profile"
                  className="hover:text-gold transition-colors"
                >
                  edit profile
                </Link>
              </p>
            </div>
            <RegisterForm
              champKey={champ.registrationKey}
              maxTeamSize={champ.maxTeamSize}
              minTeamSize={champ.minTeamSize ?? 1}
              // The per-driver exception SRA-Bot grants. Advisory here —
              // register_entry() is what actually enforces it.
              canRegisterSolo={driver.allow_gt3_team_series_solo_registration === true}
              allowedCars={champ.allowedCars}
              simSlug={simSlug}
              availableDrivers={availableDrivers}
              requiresDivision={requiresDivision}
              existingTeamNames={teams.map((t) => t.team_name)}
            />
          </>
        );
      }
    }
  }

  return (
    <>
      <div className="mb-16">{userSection}</div>
      <div className="border-t border-line pt-12">
        <DivisionCapacity rows={divisionCapacity} />
        <UnregisteredDrivers rows={unregisteredByDivision} />
        <p className="font-mono text-[11px] tracking-[.3em] uppercase text-txt-3 mb-8">
          Entry List
        </p>
        <TeamList
          teams={teams}
          maxTeamSize={champ.maxTeamSize}
          showDivisions={champ.requiresDivision !== false}
          currentDriverId={currentDriverId}
          maxRegistrations={champ.maxRegistrations}
          sharedCar={champ.sharedCar}
        />
      </div>
    </>
  );
}
