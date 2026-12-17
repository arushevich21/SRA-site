import { describe, expect, it } from 'vitest';
import { registrationCapacity } from './registration-capacity';

describe('registrationCapacity', () => {
  it('counts drivers against the cap when each driver has their own car (LIAW)', () => {
    expect(
      registrationCapacity({ confirmedTeams: 1, confirmedDrivers: 1, maxRegistrations: 65, sharedCar: false }),
    ).toEqual({ on: 'drivers', value: '1 / 65', sub: '64 spots left' });
  });

  it('counts teams against the cap on a shared-car event (Endurance)', () => {
    expect(
      registrationCapacity({ confirmedTeams: 26, confirmedDrivers: 32, maxRegistrations: 82, sharedCar: true }),
    ).toEqual({ on: 'teams', value: '26 / 82', sub: '56 spots left' });
  });

  it('says one spot, singular', () => {
    expect(
      registrationCapacity({ confirmedTeams: 0, confirmedDrivers: 64, maxRegistrations: 65, sharedCar: false }).sub,
    ).toBe('1 spot left');
  });

  it('says full at or past the cap', () => {
    for (const confirmedDrivers of [65, 66]) {
      expect(
        registrationCapacity({ confirmedTeams: 0, confirmedDrivers, maxRegistrations: 65, sharedCar: false }).sub,
      ).toBe('Full, new entries are waitlisted');
    }
  });

  it('shows a bare count when no cap is configured', () => {
    for (const maxRegistrations of [null, undefined, 0]) {
      expect(
        registrationCapacity({ confirmedTeams: 3, confirmedDrivers: 5, maxRegistrations, sharedCar: false }),
      ).toEqual({ on: 'drivers', value: '5', sub: undefined });
    }
  });
});
