import Link from 'next/link';
import { notFound } from 'next/navigation';
import { requireAdmin } from '@/lib/require-admin';
import { EventForm } from '../EventForm';
import { blankInput } from '../blank';
import { presetToInput } from '../presets';
import { getPresets, getPresetTemplate } from '../presets-store';
import { getDivisions } from '@/lib/championships-store';

export const dynamic = 'force-dynamic';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const chipCls =
  'font-mono text-[11px] tracking-[.15em] uppercase px-3 py-1.5 border transition-colors';
const chipOn = 'border-gold text-gold bg-gold/5';
const chipOff = 'border-line text-txt-3 hover:border-gold/60 hover:text-txt';

export default async function NewEventPage({
  searchParams,
}: {
  searchParams: Promise<{ preset?: string }>;
}) {
  await requireAdmin();
  const { preset: presetId } = await searchParams;
  // Postgres rejects a non-uuid outright (an error, not "no row"), so a
  // malformed id is a 404 here rather than a 500 from the query.
  if (presetId && !UUID_RE.test(presetId)) notFound();

  const [divisions, presets, preset] = await Promise.all([
    getDivisions(),
    getPresets(),
    presetId ? getPresetTemplate(presetId) : Promise.resolve(null),
  ]);
  // A stale or mistyped ?preset= should say so, not quietly open a blank form
  // the admin believes is pre-filled.
  if (presetId && !preset) notFound();

  const initial = preset ? presetToInput(preset.template) : blankInput();

  return (
    <section className="max-w-[960px] mx-auto px-7 pt-14 pb-24">
      <Link href="/admin/events"
        className="inline-flex items-center gap-2 font-mono text-[11px] tracking-[.2em] uppercase text-txt-3 hover:text-gold transition-colors mb-5">
        ← Events
      </Link>
      <span className="block font-mono text-[15px] tracking-[.3em] uppercase text-gold mb-5">— Admin</span>
      <h1 className="font-display font-black text-[clamp(36px,5vw,56px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-8">
        New Event
      </h1>

      <div className="mb-10 border border-line/50 bg-carbon-2 px-5 py-4">
        <div className="flex items-center gap-2 flex-wrap">
          <span className="font-mono text-[11px] tracking-[.3em] uppercase text-txt-3 mr-2">Start from</span>
          <Link href="/admin/events/new" className={`${chipCls} ${presetId ? chipOff : chipOn}`}
            aria-current={presetId ? undefined : 'true'}>
            Blank
          </Link>
          {presets.map((p) => (
            <Link key={p.id} href={`/admin/events/new?preset=${p.id}`}
              title={p.description ?? undefined}
              aria-current={p.id === presetId ? 'true' : undefined}
              className={`${chipCls} ${p.id === presetId ? chipOn : chipOff}`}>
              {p.name}
            </Link>
          ))}
          <Link href="/admin/events/presets"
            className="ml-auto font-mono text-[11px] tracking-[.15em] uppercase text-gold hover:text-gold-soft">
            Manage presets
          </Link>
        </div>
        {preset ? (
          <p className="mt-3 font-mono text-[12px] text-txt-3">
            Pre-filled from <span className="text-gold">{preset.name}</span>. Still to fill in: slug, title,
            registration key and season, each division&rsquo;s ACSM championship ID, and round dates.
            Registration starts closed.
          </p>
        ) : presets.length === 0 ? (
          <p className="mt-3 font-mono text-[12px] text-txt-3">
            No presets yet. Open an existing event and use &ldquo;Save as preset&rdquo; at the bottom.
          </p>
        ) : null}
      </div>

      {/* key: switching presets must remount the form, which holds its own state seeded from `initial`. */}
      <EventForm key={presetId ?? 'blank'} initial={initial} divisions={divisions} isEdit={false} />
    </section>
  );
}
