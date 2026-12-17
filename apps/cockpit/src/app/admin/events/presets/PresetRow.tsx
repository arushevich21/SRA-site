'use client';

import { useState, useTransition } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { deletePreset, renamePreset } from '../presets-actions';

const inputCls =
  'block w-full bg-carbon-2 border border-line text-txt font-mono text-sm px-3 py-2 focus:border-gold focus:outline-none';
const actionCls = 'font-mono text-[11px] tracking-[.15em] uppercase cursor-pointer disabled:opacity-50';

export function PresetRow({
  id,
  name,
  description,
}: {
  id: string;
  name: string;
  description: string | null;
}) {
  const router = useRouter();
  const [pending, startTransition] = useTransition();
  const [mode, setMode] = useState<'view' | 'rename' | 'confirm-delete'>('view');
  const [draftName, setDraftName] = useState(name);
  const [draftDesc, setDraftDesc] = useState(description ?? '');
  const [error, setError] = useState<string | null>(null);

  function onRename() {
    setError(null);
    startTransition(async () => {
      const res = await renamePreset(id, draftName, draftDesc);
      if (res.ok) {
        setMode('view');
        router.refresh();
      } else setError(res.error);
    });
  }

  function onDelete() {
    setError(null);
    startTransition(async () => {
      const res = await deletePreset(id);
      if (res.ok) router.refresh();
      else {
        setError(res.error);
        setMode('view');
      }
    });
  }

  if (mode === 'rename') {
    return (
      <div className="px-5 py-4 grid gap-3 sm:grid-cols-[1fr_2fr_auto] items-center">
        <input className={inputCls} value={draftName} maxLength={80} aria-label="Preset name"
          onChange={(e) => setDraftName(e.target.value)} />
        <input className={inputCls} value={draftDesc} maxLength={200} aria-label="Description"
          placeholder="Description (optional)" onChange={(e) => setDraftDesc(e.target.value)} />
        <div className="flex items-center gap-3">
          <button type="button" onClick={onRename} disabled={pending || draftName.trim() === ''}
            className={`${actionCls} text-gold hover:text-gold-soft`}>
            {pending ? '…' : 'Save'}
          </button>
          <button type="button" onClick={() => { setMode('view'); setDraftName(name); setDraftDesc(description ?? ''); setError(null); }}
            className={`${actionCls} text-txt-3 hover:text-txt`}>
            Cancel
          </button>
        </div>
        {error && <p role="alert" className="sm:col-span-3 font-mono text-[12px] text-gold-deep">{error}</p>}
      </div>
    );
  }

  return (
    <div className="flex items-center gap-4 px-5 py-4 flex-wrap">
      <div className="min-w-0 flex-1">
        <span className="font-display font-bold text-[16px] uppercase text-txt">{name}</span>
        {description && <p className="font-mono text-[11px] text-txt-3 mt-0.5">{description}</p>}
        {error && <p role="alert" className="font-mono text-[12px] text-gold-deep mt-1">{error}</p>}
      </div>
      {mode === 'confirm-delete' ? (
        <span className="flex items-center gap-2 shrink-0">
          <span className="font-mono text-[11px] text-gold-deep">Delete &ldquo;{name}&rdquo;?</span>
          <button type="button" onClick={onDelete} disabled={pending}
            className={`${actionCls} text-gold-deep hover:text-gold`}>
            {pending ? '…' : 'Yes'}
          </button>
          <button type="button" onClick={() => setMode('view')}
            className={`${actionCls} text-txt-3 hover:text-txt`}>
            No
          </button>
        </span>
      ) : (
        <div className="flex items-center gap-4 shrink-0">
          <Link href={`/admin/events/new?preset=${id}`} className={`${actionCls} text-gold hover:text-gold-soft`}>
            Use
          </Link>
          <button type="button" onClick={() => setMode('rename')} className={`${actionCls} text-txt-3 hover:text-txt`}>
            Rename
          </button>
          <button type="button" onClick={() => setMode('confirm-delete')} className={`${actionCls} text-txt-3 hover:text-gold-deep`}>
            Delete
          </button>
        </div>
      )}
    </div>
  );
}
