import 'server-only';
import type { ChampionshipContent } from '@/content/championships';
import { createSupabaseServerClient } from '@/lib/supabase-server';
import { supabase as adminClient } from '@/lib/supabase';

export { isWithdrawWindow } from '@/lib/championship-status';

// Identifies one event's registrations: they belong to key + season, not to
// a championship row.
export function claimKey(c: Pick<ChampionshipContent, 'registrationKey' | 'registrationSeason'>): string {
  return `${c.registrationKey}|${c.registrationSeason}`;
}

// claimKey()s of every one of `candidates` the signed-in driver holds a claim
// in, confirmed OR waitlisted (registration_drivers carries both). Empty when
// signed out, when there's no driver record, or when they're in none of them.
export async function findMyClaimKeys(candidates: ChampionshipContent[]): Promise<Set<string>> {
  const keyed = candidates.filter((c) => c.registrationKey && c.registrationSeason);
  if (keyed.length === 0) return new Set();

  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return new Set();

  const { data: driver } = await adminClient
    .from('drivers')
    .select('id')
    .eq('user_id', user.id)
    .maybeSingle();
  if (!driver) return new Set();

  const { data: claims } = await adminClient
    .from('registration_drivers')
    .select('championship_key, season')
    .eq('driver_id', driver.id)
    .in(
      'championship_key',
      keyed.map((c) => c.registrationKey!),
    );
  const claimed = new Set(
    (claims ?? []).map((c) => claimKey({ registrationKey: c.championship_key, registrationSeason: c.season })),
  );
  return new Set(keyed.map(claimKey).filter((k) => claimed.has(k)));
}

// The first of `candidates` the signed-in driver holds a claim in.
export async function findChampionshipWithMyClaim(
  candidates: ChampionshipContent[],
): Promise<ChampionshipContent | undefined> {
  const mine = await findMyClaimKeys(candidates);
  return candidates.find((c) => c.registrationKey && c.registrationSeason && mine.has(claimKey(c)));
}
