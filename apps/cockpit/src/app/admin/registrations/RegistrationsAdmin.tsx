'use client';

import { useState, useTransition } from 'react';
import { addTeamDriver, deleteRegistration, mergeIntoTeam, removeMember, setEntryClass } from './actions';
import { registrationCapacity } from '@/lib/registration-capacity';

export type AdminMember = {
  // The registrations row (car) this driver sits in — on a car-per-driver
  // championship each member has their own; on a shared-car one they all
  // share the team's single row.
  registration_id: string;
  driver_id: string;
  display_name: string | null;
  steam_id: string | null;
  discord_id: string | null;
  tier: 'gold' | 'silver' | null;
  divisionName: string | null; // Team Series division, shown for reference
};

export type AdminTeam = {
  // Display/grouping key (teams.id + status) — see page.tsx. NOT something
  // the actions key off; they take registrationIds.
  id: string;
  // teams.id (or the lone row's id when it has none). Shared by the two
  // halves of a team split across confirmed/waitlisted.
  teamId: string;
  // Every `registrations` row (car) in this team for this event: one per
  // driver on a car-per-driver championship, exactly one on a shared-car
  // one. Team-level actions apply to all of them.
  registrationIds: string[];
  team_name: string;
  car: string;
  division_id: number | null;
  division_name: string | null;
  entryClass: string | null;
  status: 'confirmed' | 'waitlisted';
  waitlistPosition: number | null;
  members: AdminMember[];
};

// A driver not yet on any entry for this event — the "Add driver" pool.
export type AdminCandidate = {
  id: string;
  display_name: string | null;
  steam_id: string | null;
  division_id: number | null;
  tier: 'gold' | 'silver' | null;
};

export type AdminChampionship = {
  key: string;
  season: string;
  title: string;
  maxTeamSize: number;
  // championships.max_registrations (null = uncapped) and shared_car; see
  // lib/registration-capacity.ts.
  maxRegistrations: number | null;
  sharedCar: boolean;
  registrationOpen: boolean;
  // 'none' = the championship doesn't grade its entries, so there is nothing
  // to bucket by and every entry shows in one list.
  grouping: 'division' | 'class' | 'none';
  teams: AdminTeam[];
  // Empty when no team has a spot open (not loaded then).
  candidates: AdminCandidate[];
};

const DIVISION_GROUPS = [
  { key: '1', label: 'Division 1' },
  { key: '2', label: 'Division 2' },
  { key: '3', label: 'Division 3' },
  { key: '4', label: 'Division 4' },
];
const ENDURANCE_CLASSES = ['Open', 'Silver', 'Bronze'];
const CLASS_GROUPS = ENDURANCE_CLASSES.map((c) => ({ key: c, label: c }));

const ALL_GROUP = [{ key: 'all', label: 'All Entries' }];

function groupsFor(champ: AdminChampionship) {
  if (champ.grouping === 'class') return CLASS_GROUPS;
  if (champ.grouping === 'none') return ALL_GROUP;
  return DIVISION_GROUPS;
}
function teamGroupKey(champ: AdminChampionship, team: AdminTeam): string | null {
  if (champ.grouping === 'class') return team.entryClass;
  if (champ.grouping === 'none') return 'all';
  return team.division_id != null ? String(team.division_id) : null;
}

export default function RegistrationsAdmin({
  championships,
}: {
  championships: AdminChampionship[];
}) {
  const [champKey, setChampKey] = useState(championships[0]?.key ?? '');
  const [tab, setTab] = useState<string>('all');
  const [pending, startTransition] = useTransition();
  const [busyId, setBusyId] = useState<string | null>(null);

  const champ = championships.find((c) => c.key === champKey) ?? championships[0];
  if (!champ) return null;

  const groups = groupsFor(champ);
  const hasUnassigned = champ.teams.some((t) => teamGroupKey(champ, t) == null);

  const teams =
    tab === 'all'
      ? champ.teams
      : tab === 'unassigned'
        ? champ.teams.filter((t) => teamGroupKey(champ, t) == null)
        : champ.teams.filter((t) => teamGroupKey(champ, t) === tab);

  const totalMembers = champ.teams.reduce((s, t) => s + t.members.length, 0);
  // The cap counts CONFIRMED entries; champ.teams here also holds waitlisted
  // ones, which are reported alongside rather than counted toward it.
  const confirmed = champ.teams.filter((t) => t.status !== 'waitlisted');
  const waitlistedCount = champ.teams.length - confirmed.length;
  const capacity = registrationCapacity({
    confirmedTeams: confirmed.length,
    confirmedDrivers: confirmed.reduce((s, t) => s + t.members.length, 0),
    maxRegistrations: champ.maxRegistrations,
    sharedCar: champ.sharedCar,
  });
  const withWaitlist = (sub: string | undefined) =>
    waitlistedCount > 0 ? [sub, `${waitlistedCount} waitlisted`].filter(Boolean).join(' · ') : sub;

  function run(id: string, fn: () => Promise<void>) {
    setBusyId(id);
    startTransition(async () => {
      try {
        await fn();
      } catch (e) {
        alert(e instanceof Error ? e.message : 'Action failed');
      } finally {
        setBusyId(null);
      }
    });
  }

  function onDeleteTeam(team: AdminTeam) {
    if (
      !confirm(
        `Delete team "${team.team_name}"? This frees ${team.members.length} driver(s) to register again. This cannot be undone.`,
      )
    )
      return;
    run(team.id, () => deleteRegistration(team.registrationIds));
  }

  function onRemoveMember(team: AdminTeam, m: AdminMember) {
    if (
      !confirm(
        `Remove ${m.display_name ?? 'this driver'} from "${team.team_name}"? The team stays under-filled and the driver can register again.`,
      )
    )
      return;
    run(`${team.id}:${m.driver_id}`, () => removeMember(m.registration_id, m.driver_id));
  }

  function onAddDriver(team: AdminTeam, c: AdminCandidate) {
    if (!confirm(`Add ${c.display_name ?? 'this driver'} to "${team.team_name}"?`)) return;
    run(`add:${team.id}`, async () => {
      // registrationIds[0]: any car of the team — the function finds the rest.
      const { error } = await addTeamDriver(team.registrationIds[0], c.id);
      if (error) throw new Error(error);
    });
  }

  function onMergeEntry(team: AdminTeam, source: AdminTeam) {
    const names = source.members.map((m) => m.display_name ?? 'unnamed driver').join(', ');
    const statusNote =
      source.status !== team.status ? ` They become ${team.status}, like the team.` : '';
    if (
      !confirm(
        `Merge "${source.team_name}" (${names}) into "${team.team_name}"?\n\n` +
          `"${source.team_name}" and its ${source.car} entry are deleted; ` +
          `${names} join${source.members.length === 1 ? 's' : ''} "${team.team_name}" in the ${team.car}.${statusNote}`,
      )
    )
      return;
    run(`add:${team.id}`, async () => {
      const { error } = await mergeIntoTeam(team.registrationIds[0], source.registrationIds[0]);
      if (error) throw new Error(error);
    });
  }

  function onSetClass(team: AdminTeam, value: string) {
    run(`class:${team.id}`, () => setEntryClass(team.registrationIds, value || null));
  }

  function exportCsv() {
    const header = [
      'team_name', 'car', 'division', 'class',
      'driver_name', 'driver_division', 'steam_id', 'discord_id', 'tier',
    ];
    const rows: string[][] = [];
    for (const t of champ.teams) {
      const base = [t.team_name, t.car, t.division_name ?? '', t.entryClass ?? ''];
      if (t.members.length === 0) {
        rows.push([...base, '', '', '', '', '']);
        continue;
      }
      for (const m of t.members) {
        rows.push([
          ...base,
          m.display_name ?? '', m.divisionName ?? '', m.steam_id ?? '', m.discord_id ?? '', m.tier ?? '',
        ]);
      }
    }
    const esc = (v: string) => (/[",\n]/.test(v) ? `"${v.replace(/"/g, '""')}"` : v);
    const csv = [header, ...rows].map((r) => r.map(esc).join(',')).join('\n');
    const blob = new Blob([csv], { type: 'text/csv;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `${champ.key}-${champ.season}-registrations.csv`;
    a.click();
    URL.revokeObjectURL(url);
  }

  return (
    <div className={pending ? 'opacity-60 pointer-events-none' : ''}>
      {championships.length > 1 && (
        <div className="flex flex-wrap gap-2 mb-6">
          {championships.map((c) => (
            <button
              key={c.key}
              onClick={() => { setChampKey(c.key); setTab('all'); }}
              className={[
                'font-mono text-[11px] tracking-[.15em] uppercase px-4 py-2 border transition-colors',
                c.key === champ.key
                  ? 'border-gold text-gold bg-gold/5'
                  : 'border-line text-txt-3 hover:text-txt',
              ].join(' ')}
            >
              {c.title}
            </button>
          ))}
        </div>
      )}

      <div className="flex items-center justify-between flex-wrap gap-4 mb-6">
        <span
          className={[
            'font-mono text-[10px] tracking-[.25em] uppercase px-3 py-1 border',
            champ.registrationOpen ? 'text-live border-live/40' : 'text-txt-3 border-line',
          ].join(' ')}
        >
          {champ.registrationOpen ? 'Registration Open' : 'Registration Closed'}
        </span>
        <button
          onClick={exportCsv}
          disabled={champ.teams.length === 0}
          className="font-mono text-[11px] tracking-[.15em] uppercase px-4 py-2 border border-line text-txt-2 hover:border-gold/50 hover:text-gold transition-colors disabled:opacity-40 disabled:cursor-not-allowed"
        >
          Export CSV ↓
        </button>
      </div>

      {/* Stats — buckets follow the championship's grouping */}
      <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-3 mb-8">
        <StatBox
          label="Total Teams"
          value={capacity.on === 'teams' ? capacity.value : String(champ.teams.length)}
          sub={capacity.on === 'teams' ? withWaitlist(capacity.sub) : undefined}
        />
        <StatBox
          label="Drivers"
          value={capacity.on === 'drivers' ? capacity.value : String(totalMembers)}
          sub={capacity.on === 'drivers' ? withWaitlist(capacity.sub) : undefined}
        />
        {groups.map((g) => {
          const gt = champ.teams.filter((t) => teamGroupKey(champ, t) === g.key);
          return (
            <StatBox
              key={g.key}
              label={g.label}
              value={`${gt.length} teams`}
              sub={`${gt.reduce((s, t) => s + t.members.length, 0)} drivers`}
            />
          );
        })}
      </div>

      {/* Tabs */}
      <div className="flex border-b border-line overflow-x-auto">
        {(['all', ...groups.map((g) => g.key), ...(hasUnassigned ? ['unassigned'] : [])]).map((t) => {
          const label =
            t === 'all' ? 'All Teams'
              : t === 'unassigned' ? 'Unassigned'
                : groups.find((g) => g.key === t)?.label ?? t;
          return (
            <button
              key={t}
              onClick={() => setTab(t)}
              className={[
                'font-mono text-[10px] tracking-[.2em] uppercase px-5 py-3 border-r border-line whitespace-nowrap transition-colors shrink-0',
                tab === t ? 'bg-panel-2 text-txt' : 'text-txt-3 hover:text-txt',
              ].join(' ')}
            >
              {label}
            </button>
          );
        })}
      </div>

      <div className="border border-line border-t-0">
        {teams.length === 0 ? (
          <p className="font-mono text-[12px] text-txt-3 px-5 py-6">No teams here yet.</p>
        ) : (
          teams.map((team, i) => (
            <TeamRow
              key={team.id}
              champ={champ}
              team={team}
              stripe={i % 2 === 1}
              busyId={busyId}
              onDeleteTeam={onDeleteTeam}
              onRemoveMember={onRemoveMember}
              onAddDriver={onAddDriver}
              onMergeEntry={onMergeEntry}
              onSetClass={onSetClass}
            />
          ))
        )}
      </div>
    </div>
  );
}

function StatBox({ label, value, sub }: { label: string; value: string; sub?: string }) {
  return (
    <div className="border border-line bg-panel px-4 py-3">
      <p className="font-mono text-[9px] tracking-[.3em] uppercase text-txt-3 mb-1">{label}</p>
      <p className="font-mono text-[17px] font-bold text-txt leading-tight">{value}</p>
      {sub && <p className="font-mono text-[10px] text-txt-3 mt-0.5">{sub}</p>}
    </div>
  );
}

function TeamRow({
  champ, team, stripe, busyId, onDeleteTeam, onRemoveMember, onAddDriver, onMergeEntry, onSetClass,
}: {
  champ: AdminChampionship;
  team: AdminTeam;
  stripe: boolean;
  busyId: string | null;
  onDeleteTeam: (t: AdminTeam) => void;
  onRemoveMember: (t: AdminTeam, m: AdminMember) => void;
  onAddDriver: (t: AdminTeam, c: AdminCandidate) => void;
  onMergeEntry: (t: AdminTeam, source: AdminTeam) => void;
  onSetClass: (t: AdminTeam, value: string) => void;
}) {
  const spotsOpen = champ.maxTeamSize - team.members.length;
  const isClass = champ.grouping === 'class';

  return (
    <div
      className={[
        'flex items-start gap-4 px-5 py-3 border-b border-line/30 last:border-b-0 flex-wrap',
        stripe ? 'bg-panel-2/20' : '',
      ].join(' ')}
    >
      <div className="w-[200px] shrink-0">
        <p className="font-display font-bold text-[13px] uppercase text-txt leading-tight">
          {team.team_name}
        </p>
        <p className="font-mono text-[10px] text-txt-3 mt-0.5 leading-tight">{team.car}</p>
        {isClass ? (
          <select
            value={team.entryClass ?? ''}
            onChange={(e) => onSetClass(team, e.target.value)}
            disabled={busyId === `class:${team.id}`}
            className="mt-1.5 bg-carbon-2 border border-line text-txt font-mono text-[11px] px-2 py-1 focus:border-gold focus:outline-none disabled:opacity-50"
          >
            <option value="">— Unassigned —</option>
            {ENDURANCE_CLASSES.map((c) => (
              <option key={c} value={c}>{c}</option>
            ))}
          </select>
        ) : champ.grouping === 'division' ? (
          <p className="font-mono text-[10px] text-txt-3/60 mt-0.5">
            {team.division_name ?? '—'}
          </p>
        ) : null}
        {/* Waitlisted entries appear here but not on the public entry list —
            this page exists to act on them, so say which they are. */}
        {team.status === 'waitlisted' && (
          <p className="font-mono text-[10px] text-gold-deep mt-0.5">
            Waitlisted
            {team.waitlistPosition != null ? ` #${team.waitlistPosition}` : ''}
          </p>
        )}
      </div>

      <div className="flex flex-col gap-2 flex-1 min-w-[260px]">
        {team.members.map((m) => {
          const memberBusy = busyId === `${team.id}:${m.driver_id}`;
          return (
            <div key={m.driver_id} className="flex items-center gap-3 flex-wrap">
              <span className="font-mono text-[12px] text-txt-2 min-w-[140px]">
                {m.display_name ?? '—'}
                {m.tier && <span className="text-txt-3/50"> · {m.tier}</span>}
              </span>
              {isClass && (
                <span className="font-mono text-[10px] text-txt-3/70">
                  {m.divisionName ?? 'No division'}
                </span>
              )}
              <span className="font-mono text-[10px] text-txt-3/70">
                Steam: <span className="text-txt-3">{m.steam_id ?? '—'}</span>
              </span>
              <span className="font-mono text-[10px] text-txt-3/70">
                Discord: <span className="text-txt-3">{m.discord_id ?? '—'}</span>
              </span>
              <button
                onClick={() => onRemoveMember(team, m)}
                disabled={memberBusy}
                className="font-mono text-[10px] tracking-[.1em] uppercase text-txt-3/60 hover:text-red-400 transition-colors disabled:opacity-40"
              >
                {memberBusy ? '…' : 'Remove'}
              </button>
            </div>
          );
        })}
        {spotsOpen > 0 && (
          <div className="flex items-start gap-3 flex-wrap">
            <span className="font-mono text-[10px] text-txt-3/40 italic py-1">
              {spotsOpen} spot{spotsOpen === 1 ? '' : 's'} open
            </span>
            <AddDriverPicker
              champ={champ}
              team={team}
              busy={busyId === `add:${team.id}`}
              onPick={(c) => onAddDriver(team, c)}
              onPickEntry={(source) => onMergeEntry(team, source)}
            />
          </div>
        )}
      </div>

      <div className="shrink-0 self-center">
        <button
          onClick={() => onDeleteTeam(team)}
          disabled={busyId === team.id}
          className="font-mono text-[10px] tracking-[.1em] uppercase px-3 py-1.5 border border-line text-txt-3 hover:border-red-500/50 hover:text-red-400 transition-colors disabled:opacity-40"
        >
          {busyId === team.id ? 'Deleting…' : 'Delete Team'}
        </button>
      </div>
    </div>
  );
}

// "Add driver" for a team with a spot open: a search box over the drivers
// not yet entered in this event. On a division-grouped championship only the
// team's own division is offered (admin_add_team_driver() enforces the same
// rule); Endurance and ungraded championships offer everyone.
//
// Below them, other entries already registered that would fit in the open
// spots — picking one merges it in (mergeIntoTeam): for two drivers who each
// registered solo but share a car.
function AddDriverPicker({
  champ, team, busy, onPick, onPickEntry,
}: {
  champ: AdminChampionship;
  team: AdminTeam;
  busy: boolean;
  onPick: (c: AdminCandidate) => void;
  onPickEntry: (source: AdminTeam) => void;
}) {
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState('');

  const spotsOpen = champ.maxTeamSize - team.members.length;
  const sameDivision = (divisionId: number | null) =>
    champ.grouping !== 'division' || (team.division_id != null && divisionId === team.division_id);

  const pool = champ.candidates.filter((c) => sameDivision(c.division_id));
  const entryPool = champ.teams.filter(
    (t) =>
      t.teamId !== team.teamId &&
      t.members.length > 0 &&
      t.members.length <= spotsOpen &&
      sameDivision(t.division_id),
  );

  const q = query.trim().toLowerCase();
  const matches = (q
    ? pool.filter(
        (c) => (c.display_name ?? '').toLowerCase().includes(q) || (c.steam_id ?? '').includes(q),
      )
    : pool
  ).slice(0, 8);
  const entryMatches = (q
    ? entryPool.filter(
        (t) =>
          t.team_name.toLowerCase().includes(q) ||
          t.members.some(
            (m) => (m.display_name ?? '').toLowerCase().includes(q) || (m.steam_id ?? '').includes(q),
          ),
      )
    : entryPool
  ).slice(0, 5);

  function close() {
    setOpen(false);
    setQuery('');
  }

  if (!open) {
    return (
      <button
        onClick={() => setOpen(true)}
        disabled={busy}
        className="font-mono text-[10px] tracking-[.1em] uppercase px-2.5 py-1 border border-line text-txt-3 hover:border-gold/50 hover:text-gold transition-colors disabled:opacity-40"
      >
        {busy ? 'Adding…' : '+ Add driver'}
      </button>
    );
  }

  return (
    <div className="flex flex-col gap-1.5 min-w-[260px]">
      <div className="flex items-center gap-2">
        <input
          id={`add-driver-${team.id}`}
          autoFocus
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          onKeyDown={(e) => e.key === 'Escape' && setOpen(false)}
          placeholder={
            champ.grouping === 'division'
              ? `Search ${team.division_name ?? 'division'} drivers…`
              : 'Search drivers…'
          }
          aria-label={`Add a driver to ${team.team_name}`}
          className="flex-1 bg-carbon-2 border border-line text-txt font-mono text-[11px] px-2 py-1 focus:border-gold focus:outline-none"
        />
        <button
          onClick={close}
          className="font-mono text-[10px] tracking-[.1em] uppercase text-txt-3/60 hover:text-txt transition-colors"
        >
          Cancel
        </button>
      </div>
      {pool.length === 0 ? (
        <p className="font-mono text-[10px] text-txt-3/60">
          {champ.grouping === 'division' && team.division_id == null
            ? 'This team has no division, so no driver can be matched to it.'
            : 'No unregistered drivers in this division.'}
        </p>
      ) : matches.length === 0 ? (
        <p className="font-mono text-[10px] text-txt-3/60">No unregistered driver matches.</p>
      ) : (
        <ul className="border border-line divide-y divide-line/40">
          {matches.map((c) => (
            <li key={c.id}>
              <button
                onClick={() => {
                  close();
                  onPick(c);
                }}
                className="w-full flex items-center gap-3 px-2 py-1.5 text-left hover:bg-panel-2 transition-colors"
              >
                <span className="font-mono text-[11px] text-txt-2 flex-1 min-w-0 truncate">
                  {c.display_name ?? '—'}
                  {c.tier && <span className="text-txt-3/50"> · {c.tier}</span>}
                </span>
                <span className="font-mono text-[10px] text-txt-3/60 shrink-0">
                  {c.steam_id ? `Steam ${c.steam_id}` : 'No Steam ID'}
                </span>
              </button>
            </li>
          ))}
        </ul>
      )}
      {pool.length > matches.length && !q && (
        <p className="font-mono text-[10px] text-txt-3/40">
          Showing 8 of {pool.length}. Type to search by name or Steam ID.
        </p>
      )}
      {entryMatches.length > 0 && (
        <>
          <p className="font-mono text-[9px] tracking-[.2em] uppercase text-txt-3/60 mt-1">
            Already registered — merge into this team
          </p>
          <ul className="border border-line divide-y divide-line/40">
            {entryMatches.map((t) => (
              <li key={t.id}>
                <button
                  onClick={() => {
                    close();
                    onPickEntry(t);
                  }}
                  className="w-full flex items-center gap-3 px-2 py-1.5 text-left hover:bg-panel-2 transition-colors"
                >
                  <span className="font-mono text-[11px] text-txt-2 flex-1 min-w-0 truncate">
                    {t.members.map((m) => m.display_name ?? '—').join(', ')}
                    <span className="text-txt-3/50"> · {t.team_name}</span>
                  </span>
                  <span className="font-mono text-[10px] text-txt-3/60 shrink-0">
                    {t.car}
                    {t.status === 'waitlisted' ? ' · waitlisted' : ''}
                  </span>
                </button>
              </li>
            ))}
          </ul>
        </>
      )}
      {entryPool.length > entryMatches.length && !q && (
        <p className="font-mono text-[10px] text-txt-3/40">
          Showing 5 of {entryPool.length} registered entries. Type to search.
        </p>
      )}
    </div>
  );
}
