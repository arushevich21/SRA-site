// How full an event is, against its configured cap.
//
// championships.max_registrations is a HARD cap on CONFIRMED entries, enforced
// by register_entry(): past it, entries are waitlisted. An entry is one car:
// a whole team on a shared-car event (Endurance), one driver otherwise (GT3
// Team Series, LIAW). So the count is teams or drivers accordingly.
//
// This replaced "drivers / (teams x max team size) - N% filled", which only
// counted seats in teams that already existed: one solo entry read
// "1 / 1 - 100% filled" and drivers took the event for full.

export type CapacityTile = {
  // Which tile the cap belongs on: the one that counts entries.
  on: 'teams' | 'drivers';
  value: string;
  sub: string | undefined;
};

export function registrationCapacity(args: {
  confirmedTeams: number;
  confirmedDrivers: number;
  maxRegistrations: number | null | undefined;
  sharedCar: boolean | undefined;
}): CapacityTile {
  const on = args.sharedCar ? 'teams' : 'drivers';
  const entries = on === 'teams' ? args.confirmedTeams : args.confirmedDrivers;
  const cap = args.maxRegistrations && args.maxRegistrations > 0 ? args.maxRegistrations : null;

  if (cap == null) return { on, value: String(entries), sub: undefined };

  const left = cap - entries;
  return {
    on,
    value: `${entries} / ${cap}`,
    sub: left <= 0 ? 'Full, new entries are waitlisted' : `${left} ${left === 1 ? 'spot' : 'spots'} left`,
  };
}
