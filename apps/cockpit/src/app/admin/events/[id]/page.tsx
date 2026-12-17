import Link from 'next/link';
import { notFound } from 'next/navigation';
import { requireAdmin } from '@/lib/require-admin';
import {
  getAccsmTargetsForKey,
  getChampionshipRowById,
  getDivisions,
  getRaceNightsForChampionship,
} from '@/lib/championships-store';
import { getEventRegistrationSummary } from '@/lib/registrations';
import { EventForm } from '../EventForm';
import { rowToInput } from '../row-to-input';
import { PromoteButton } from '../PromoteButton';
import { SavePresetPanel } from '../SavePresetPanel';
import { getPresets } from '../presets-store';

export const dynamic = 'force-dynamic';

export default async function EditEventPage({ params }: { params: Promise<{ id: string }> }) {
  await requireAdmin();
  const { id } = await params;
  const row = await getChampionshipRowById(id);
  if (!row) notFound();

  // Nothing to show until the event has a registration key/season assigned
  // (see the "Registration" section of the form above) — registrations are
  // keyed by those, not the championship's DB id.
  const summary =
    row.registration_key && row.registration_season
      ? await getEventRegistrationSummary(row.registration_key, row.registration_season, row.max_registrations)
      : null;

  // Division targets hang off registration_key, so an event without one has
  // none by construction — skip the query rather than asking for rows keyed by
  // null.
  const [divisionTargets, divisions, raceNights, presets] = await Promise.all([
    row.registration_key ? getAccsmTargetsForKey(row.registration_key) : Promise.resolve([]),
    getDivisions(),
    getRaceNightsForChampionship(id),
    getPresets(),
  ]);

  return (
    <section className="max-w-[960px] mx-auto px-7 pt-14 pb-24">
      <Link href="/admin/events"
        className="inline-flex items-center gap-2 font-mono text-[11px] tracking-[.2em] uppercase text-txt-3 hover:text-gold transition-colors mb-5">
        ← Events
      </Link>
      <span className="block font-mono text-[15px] tracking-[.3em] uppercase text-gold mb-5">— Admin</span>
      <h1 className="font-display font-black text-[clamp(36px,5vw,56px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-10">
        Edit Event
      </h1>

      <EventForm initial={rowToInput(row, divisionTargets, raceNights)} divisions={divisions} isEdit />

      <SavePresetPanel
        championshipId={id}
        eventTitle={row.title}
        presets={presets.map((p) => ({ id: p.id, name: p.name }))}
      />

      {summary && (
        <div className="mt-14 border-t border-line pt-8">
          <h2 className="font-display font-bold text-[16px] uppercase text-gold mb-1">Registrations</h2>
          {/* Registrations belong to key + season, not to this event row. Shown so
              an event reused for a new season visibly still counts the old one;
              the fix is a new Registration season above, not deleting entries. */}
          <p className="font-mono text-[11px] text-txt-3 mb-4">
            Counting {row.registration_key} · season {row.registration_season}. To start a new season,
            change the Registration season above; past entries stay with their season.
          </p>
          <p className="font-mono text-[13px] text-txt-2 mb-6">
            {summary.confirmedCount} confirmed
            {summary.maxRegistrations != null ? ` / ${summary.maxRegistrations} max` : ' (no cap)'}
          </p>

          <h3 className="font-mono text-[11px] tracking-[.3em] uppercase text-txt-3 mb-3">
            Waitlist ({summary.waitlisted.length})
          </h3>
          {summary.waitlisted.length === 0 ? (
            <p className="font-mono text-[12px] text-txt-3">No waitlisted entries.</p>
          ) : (
            <div className="border border-line">
              {summary.waitlisted.map((w, i) => (
                <div key={w.id}
                  className={['flex items-center gap-4 px-5 py-3 flex-wrap', i < summary.waitlisted.length - 1 ? 'border-b border-line/50' : ''].join(' ')}>
                  <span className="font-mono text-[12px] text-txt-3 w-8 shrink-0">#{w.waitlistPosition}</span>
                  <div className="min-w-0 flex-1">
                    <span className="font-display font-bold text-[14px] uppercase text-txt">
                      {w.teamName ?? 'Unnamed entry'}
                    </span>
                    {w.raceNumber != null && (
                      <span className="font-mono text-[11px] text-txt-3 ml-2">#{w.raceNumber}</span>
                    )}
                    {w.entryClass && (
                      <span className="font-mono text-[11px] text-txt-3 ml-2">{w.entryClass}</span>
                    )}
                  </div>
                  <PromoteButton registrationId={w.id} />
                </div>
              ))}
            </div>
          )}
        </div>
      )}
    </section>
  );
}
