import 'server-only';
import { supabase } from '@/lib/supabase';

// Reads for championship_presets (RLS on, no policies: service role only).
// Callers are admin pages that have already passed requireAdmin().

export type PresetSummary = {
  id: string;
  name: string;
  description: string | null;
  updatedAt: string;
};

export async function getPresets(): Promise<PresetSummary[]> {
  const { data, error } = await supabase
    .from('championship_presets')
    .select('id, name, description, updated_at')
    .order('name');
  if (error) throw new Error(error.message);
  return (data ?? []).map((p) => ({
    id: p.id as string,
    name: p.name as string,
    description: (p.description as string | null) ?? null,
    updatedAt: p.updated_at as string,
  }));
}

// The raw template, deliberately typed unknown: it is jsonb and goes through
// presetToInput(), which validates every field.
export async function getPresetTemplate(
  id: string,
): Promise<{ name: string; template: unknown } | null> {
  const { data, error } = await supabase
    .from('championship_presets')
    .select('name, template')
    .eq('id', id)
    .maybeSingle();
  if (error) throw new Error(error.message);
  return data ? { name: data.name as string, template: data.template as unknown } : null;
}
