'use server';

import { revalidatePath } from 'next/cache';
import { requireAdmin } from '@/lib/require-admin';
import { supabase } from '@/lib/supabase';
import {
  getAccsmTargetsForKey,
  getChampionshipRowById,
  getRaceNightsForChampionship,
} from '@/lib/championships-store';
import { rowToInput } from './row-to-input';
import { inputToPreset } from './presets';

export type PresetResult = { ok: true; id: string } | { ok: false; error: string };

const PRESETS_PATH = '/admin/events/presets';

function friendly(error: { code?: string; message: string }, name: string): string {
  if (error.code === '23505') return `A preset called "${name}" already exists. Pick another name, or overwrite it.`;
  if (error.code === '23514') return 'The preset name cannot be blank.';
  return error.message;
}

// Snapshots an event AS SAVED in the database, not the form's unsaved state:
// a preset should only ever hold settings that have actually been saved
// and validated once by saveChampionship.
//
// overwriteId set = replace that preset's template (name/description kept
// unless new ones are given); unset = create a new preset.
export async function savePresetFromEvent(args: {
  championshipId: string;
  name: string;
  description?: string;
  overwriteId?: string;
}): Promise<PresetResult> {
  await requireAdmin();

  const name = args.name.trim();
  const description = args.description?.trim() || null;
  if (!args.overwriteId && name === '') return { ok: false, error: 'Give the preset a name.' };

  const row = await getChampionshipRowById(args.championshipId);
  if (!row) return { ok: false, error: 'That event no longer exists.' };

  const [targets, raceNights] = await Promise.all([
    row.registration_key ? getAccsmTargetsForKey(row.registration_key) : Promise.resolve([]),
    getRaceNightsForChampionship(args.championshipId),
  ]);
  const template = inputToPreset(rowToInput(row, targets, raceNights));

  if (args.overwriteId) {
    const patch: Record<string, unknown> = { template };
    if (name !== '') patch.name = name;
    if (description) patch.description = description;
    const { data, error } = await supabase
      .from('championship_presets')
      .update(patch)
      .eq('id', args.overwriteId)
      .select('id')
      .maybeSingle();
    if (error) return { ok: false, error: friendly(error, name) };
    if (!data) return { ok: false, error: 'That preset no longer exists.' };
    revalidatePath(PRESETS_PATH);
    return { ok: true, id: data.id as string };
  }

  const { data, error } = await supabase
    .from('championship_presets')
    .insert({ name, description, template })
    .select('id')
    .single();
  if (error) return { ok: false, error: friendly(error, name) };
  revalidatePath(PRESETS_PATH);
  return { ok: true, id: data.id as string };
}

export async function renamePreset(id: string, name: string, description: string): Promise<PresetResult> {
  await requireAdmin();
  const trimmed = name.trim();
  if (trimmed === '') return { ok: false, error: 'Give the preset a name.' };

  const { data, error } = await supabase
    .from('championship_presets')
    .update({ name: trimmed, description: description.trim() || null })
    .eq('id', id)
    .select('id')
    .maybeSingle();
  if (error) return { ok: false, error: friendly(error, trimmed) };
  if (!data) return { ok: false, error: 'That preset no longer exists.' };
  revalidatePath(PRESETS_PATH);
  return { ok: true, id };
}

export async function deletePreset(id: string): Promise<PresetResult> {
  await requireAdmin();
  const { error } = await supabase.from('championship_presets').delete().eq('id', id);
  if (error) return { ok: false, error: error.message };
  revalidatePath(PRESETS_PATH);
  return { ok: true, id };
}
