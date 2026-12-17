import { describe, expect, it } from 'vitest';
import type { ChampionshipInput } from './actions';
import { blankInput } from './blank';
import { inputToPreset, presetToInput } from './presets';

// A filled-in GT3 Team Series-shaped event: every identity/unique field set,
// so the tests can prove none of them survive a round trip.
function teamSeries(): ChampionshipInput {
  return {
    ...blankInput(),
    id: '11111111-1111-1111-1111-111111111111',
    slug: 'gt3-team-series-s19',
    title: 'GT3 Team Series S19',
    classTag: 'GT3',
    formatTag: 'Team',
    classes: ['GT3'],
    raceFormat: '60 min',
    raceDays: 'Tue / Wed',
    rulesBullets: ['Two drivers per team'],
    discordLinks: [{ label: 'Chat', url: 'https://discord.gg/x' }],
    resultsUrl: 'https://example.com/results',
    resultsLabel: 'Results',
    emperorChampionshipId: '',
    simgridId: '123',
    standingsKey: 'gt3-s19',
    registrationKey: 'gt3-team-series',
    registrationSeason: 'S19',
    registrationOpen: true,
    maxTeamSize: '2',
    minTeamSize: '2',
    maxRegistrations: '80',
    allowedCars: ['Ferrari 296 GT3'],
    requiresDivision: true,
    sharedCar: false,
    teaserOnly: true,
    concluded: true,
    sortOrder: 5,
    divisionTargets: [
      { divisionId: '1', championshipId: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' },
      { divisionId: '2', championshipId: 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb' },
      { divisionId: '', championshipId: '' }, // unfilled "+ Add division" slot
    ],
    raceNights: [{ divisionId: '2', dayOffset: '1' }],
    rounds: [
      { round: 1, track: 'Monza', raceLength: '60 min', startsAt: '2026-09-01T20:00', emperorTrack: 'monza', emperorRawTrackName: 'monza', hotlapReleased: true },
      { round: 2, track: '', raceLength: '', startsAt: '', emperorTrack: '', emperorRawTrackName: '', hotlapReleased: false },
      { round: 3, track: 'Spa', raceLength: '60 min', startsAt: '2026-09-15', emperorTrack: 'spa', emperorRawTrackName: 'spa', hotlapReleased: false },
    ],
  };
}

describe('inputToPreset', () => {
  it('keeps no field that identifies one event', () => {
    const json = JSON.stringify(inputToPreset(teamSeries()));
    for (const leaked of [
      'gt3-team-series-s19', 'GT3 Team Series S19', 'gt3-team-series', 'S19', 'gt3-s19',
      'aaaaaaaa-aaaa', 'bbbbbbbb-bbbb', '2026-09-01', 'discord.gg', 'example.com/results',
    ]) {
      expect(json).not.toContain(leaked);
    }
  });

  it('keeps division ids, dropping blank rows, but not their ACSM ids', () => {
    expect(inputToPreset(teamSeries()).divisionIds).toEqual(['1', '2']);
  });

  it('keeps rounds with a track, without dates', () => {
    expect(inputToPreset(teamSeries()).rounds).toEqual([
      { track: 'Monza', raceLength: '60 min', emperorTrack: 'monza', emperorRawTrackName: 'monza' },
      { track: 'Spa', raceLength: '60 min', emperorTrack: 'spa', emperorRawTrackName: 'spa' },
    ]);
  });
});

describe('presetToInput', () => {
  it('round-trips the registration rules', () => {
    const form = presetToInput(inputToPreset(teamSeries()));
    expect(form).toMatchObject({
      game: 'ACC', classTag: 'GT3', formatTag: 'Team', classes: ['GT3'],
      raceFormat: '60 min', raceDays: 'Tue / Wed', rulesBullets: ['Two drivers per team'],
      maxTeamSize: '2', minTeamSize: '2', maxRegistrations: '80',
      allowedCars: ['Ferrari 296 GT3'], requiresDivision: true, sharedCar: false,
      raceNights: [{ divisionId: '2', dayOffset: '1' }],
    });
  });

  it('comes out as a new, unpublished event with registration closed', () => {
    const form = presetToInput(inputToPreset(teamSeries()));
    expect(form.id).toBeUndefined();
    expect(form).toMatchObject({
      slug: '', title: '', registrationKey: '', registrationSeason: '', standingsKey: '',
      simgridId: '', emperorChampionshipId: '', resultsUrl: '', discordLinks: [],
      registrationOpen: false, teaserOnly: false, concluded: false, sortOrder: 0,
    });
  });

  it('closes registration even if a stored template says otherwise', () => {
    expect(presetToInput({ ...inputToPreset(teamSeries()), registrationOpen: true }).registrationOpen).toBe(false);
  });

  it('gives each division an empty ACSM id', () => {
    expect(presetToInput(inputToPreset(teamSeries())).divisionTargets).toEqual([
      { divisionId: '1', championshipId: '' },
      { divisionId: '2', championshipId: '' },
    ]);
  });

  it('renumbers rounds and leaves them undated and unreleased', () => {
    expect(presetToInput(inputToPreset(teamSeries())).rounds).toEqual([
      { round: 1, track: 'Monza', raceLength: '60 min', startsAt: '', emperorTrack: 'monza', emperorRawTrackName: 'monza', hotlapReleased: false },
      { round: 2, track: 'Spa', raceLength: '60 min', startsAt: '', emperorTrack: 'spa', emperorRawTrackName: 'spa', hotlapReleased: false },
    ]);
  });

  it('falls back to a blank form for anything that is not an object', () => {
    for (const bad of [null, undefined, 'x', 42, [1, 2]]) {
      expect(presetToInput(bad)).toEqual(blankInput());
    }
  });

  it('fills fields missing from an older template with defaults and ignores wrong types', () => {
    const form = presetToInput({ classTag: 'GT4', maxTeamSize: 3, allowedCars: ['A', 7], rounds: 'nope' });
    expect(form.classTag).toBe('GT4');
    expect(form.maxTeamSize).toBe(blankInput().maxTeamSize);
    expect(form.allowedCars).toEqual(['A']);
    expect(form.rounds).toEqual([]);
    expect(form.requiresDivision).toBe(blankInput().requiresDivision);
  });
});
