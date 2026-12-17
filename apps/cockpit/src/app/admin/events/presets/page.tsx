import Link from 'next/link';
import { requireAdmin } from '@/lib/require-admin';
import { getPresets } from '../presets-store';
import { PresetRow } from './PresetRow';

export const dynamic = 'force-dynamic';

export default async function AdminPresetsPage() {
  await requireAdmin();
  const presets = await getPresets();

  return (
    <section className="max-w-[960px] mx-auto px-7 pt-14 pb-24">
      <Link href="/admin/events"
        className="inline-flex items-center gap-2 font-mono text-[11px] tracking-[.2em] uppercase text-txt-3 hover:text-gold transition-colors mb-5">
        ← Events
      </Link>
      <span className="block font-mono text-[15px] tracking-[.3em] uppercase text-gold mb-5">— Admin</span>
      <h1 className="font-display font-black text-[clamp(36px,5vw,56px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-4">
        Event Presets
      </h1>
      <p className="font-mono text-[12px] text-txt-3 mb-10 max-w-[640px]">
        Saved setups to start a new event from. To make or update one, open an event and use
        &ldquo;Save as preset&rdquo; at the bottom of its page.
      </p>

      {presets.length === 0 ? (
        <div className="border border-line/50 bg-carbon-2 px-8 py-12 text-center">
          <p className="font-mono text-[13px] tracking-[.2em] uppercase text-txt-3">No presets yet</p>
        </div>
      ) : (
        <div className="border border-line divide-y divide-line/50">
          {presets.map((p) => (
            <PresetRow key={p.id} id={p.id} name={p.name} description={p.description} />
          ))}
        </div>
      )}
    </section>
  );
}
