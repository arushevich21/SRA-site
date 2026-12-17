'use client';

import { useState, useTransition } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { savePresetFromEvent } from './presets-actions';

const labelCls = 'font-mono text-[11px] tracking-[.3em] uppercase text-txt-3';
const inputCls =
  'mt-2 block w-full bg-carbon-2 border border-line text-txt font-mono text-sm px-3 py-2 focus:border-gold focus:outline-none';

const NEW = '__new__';

// "Save as preset" on the Edit Event page. Snapshots the event as last SAVED
// (the server re-reads it), so unsaved form edits are not included; the copy
// says so rather than leaving the admin to discover it.
export function SavePresetPanel({
  championshipId,
  eventTitle,
  presets,
}: {
  championshipId: string;
  eventTitle: string;
  presets: { id: string; name: string }[];
}) {
  const router = useRouter();
  const [pending, startTransition] = useTransition();
  const [open, setOpen] = useState(false);
  const [target, setTarget] = useState(NEW);
  const [name, setName] = useState('');
  const [description, setDescription] = useState('');
  const [message, setMessage] = useState<{ ok: boolean; text: string } | null>(null);

  const overwriting = target !== NEW;
  const overwriteName = presets.find((p) => p.id === target)?.name ?? '';

  function onSave() {
    setMessage(null);
    startTransition(async () => {
      const res = await savePresetFromEvent({
        championshipId,
        name,
        description,
        overwriteId: overwriting ? target : undefined,
      });
      if (res.ok) {
        setMessage({ ok: true, text: overwriting ? `Updated "${name.trim() || overwriteName}".` : `Saved "${name.trim()}".` });
        setName('');
        setDescription('');
        setTarget(NEW);
        router.refresh();
      } else {
        setMessage({ ok: false, text: res.error });
      }
    });
  }

  if (!open) {
    return (
      <div className="mt-14 border-t border-line pt-8 flex items-center gap-4 flex-wrap">
        <button type="button" onClick={() => setOpen(true)}
          className="font-mono text-[12px] tracking-[.2em] uppercase text-gold border border-gold/40 px-4 py-2 hover:bg-gold/5 transition-colors cursor-pointer">
          Save as preset
        </button>
        <span className="font-mono text-[12px] text-txt-3">
          Reuse this event&rsquo;s setup for a future one.{' '}
          <Link href="/admin/events/presets" className="text-gold hover:text-gold-soft">Manage presets</Link>
        </span>
      </div>
    );
  }

  return (
    <div className="mt-14 border-t border-line pt-8">
      <h2 className="font-display font-bold text-[16px] uppercase text-gold mb-2">Save as preset</h2>
      <p className="font-mono text-[12px] text-txt-3 mb-6 max-w-[640px]">
        Copies {eventTitle || 'this event'} as last saved: registration rules, divisions, race nights,
        rounds (tracks and lengths, no dates) and the event details. Leaves out the slug, title,
        registration key and season, ACSM and SimGrid IDs, and dates. Save the form above first if
        you&rsquo;ve changed anything.
      </p>

      <div className="grid gap-5 sm:grid-cols-2 max-w-[640px]">
        <label className="block">
          <span className={labelCls}>Save to</span>
          <select className={inputCls} value={target}
            onChange={(e) => { setTarget(e.target.value); setMessage(null); }}>
            <option value={NEW}>New preset</option>
            {presets.map((p) => (
              <option key={p.id} value={p.id}>Overwrite: {p.name}</option>
            ))}
          </select>
        </label>
        <label className="block">
          <span className={labelCls}>{overwriting ? 'Rename (optional)' : 'Name'}</span>
          <input className={inputCls} value={name} maxLength={80}
            placeholder={overwriting ? overwriteName : 'e.g. GT3 Team Series'}
            onChange={(e) => setName(e.target.value)} />
        </label>
        <label className="block sm:col-span-2">
          <span className={labelCls}>Description (optional)</span>
          <input className={inputCls} value={description} maxLength={200}
            placeholder="e.g. 4 divisions, teams of 2, D2/D4 race the next night"
            onChange={(e) => setDescription(e.target.value)} />
        </label>
      </div>

      <div className="mt-6 flex items-center gap-4 flex-wrap">
        <button type="button" onClick={onSave} disabled={pending || (!overwriting && name.trim() === '')}
          className="bg-gold text-carbon font-mono text-[12px] tracking-[.2em] uppercase font-bold px-5 py-2.5 hover:bg-gold-soft transition-colors cursor-pointer disabled:opacity-50 disabled:cursor-not-allowed">
          {pending ? 'Saving…' : overwriting ? 'Overwrite preset' : 'Save preset'}
        </button>
        <button type="button" onClick={() => { setOpen(false); setMessage(null); }}
          className="font-mono text-[11px] tracking-[.15em] uppercase text-txt-3 hover:text-txt cursor-pointer">
          Cancel
        </button>
        {message && (
          <span role="status" className={`font-mono text-[12px] ${message.ok ? 'text-gold' : 'text-gold-deep'}`}>
            {message.text}
          </span>
        )}
      </div>
    </div>
  );
}
