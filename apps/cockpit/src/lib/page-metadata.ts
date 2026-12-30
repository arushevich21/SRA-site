import 'server-only';
import type { Metadata } from 'next';
import type { ChampionshipContent } from '@/content/championships';
import { getSimBySlug, type SimConfig } from '@/content/sims';
import { getAccTrackMeta } from './acc/leaderboard-shell';
import { getChampionships } from './championships-store';

// Titles and descriptions for the public pages.
//
// Pages return only { title, description }. The root layout supplies the
// " · Sim Racing Alliance" title suffix and the share image, and Next copies
// each page's title and description into its Open Graph and Twitter tags. A
// page that sets its own `openGraph` replaces the root's object whole, share
// image included, so it must bring its own images (see wrapped/s19/league).
//
// Unknown slugs return {}: the page itself calls notFound().

export async function simMetadata(
  params: Promise<{ sim: string }>,
  build: (sim: SimConfig) => Metadata,
): Promise<Metadata> {
  const sim = getSimBySlug((await params).sim);
  return sim ? build(sim) : {};
}

export async function championshipMetadata(
  params: Promise<{ sim: string; slug: string }>,
  build: (champ: ChampionshipContent, sim: SimConfig) => Metadata,
): Promise<Metadata> {
  const { sim: simSlug, slug } = await params;
  const sim = getSimBySlug(simSlug);
  if (!sim) return {};
  // The page loads this too; React cache() makes it one read.
  const champ = (await getChampionships()).find((c) => c.game === sim.game && c.slug === slug);
  return champ ? build(champ, sim) : {};
}

// ACC only. `frozen` must match the page's own setting: a finite cache read
// here would cap how long an archived season's page stays cached.
export async function accTrackMetadata(
  simSlug: string,
  trackKey: string,
  build: (trackName: string) => Metadata,
  opts: { frozen?: boolean } = {},
): Promise<Metadata> {
  if (getSimBySlug(simSlug)?.game !== 'ACC') return {};
  const track = await getAccTrackMeta(trackKey, opts);
  return track ? build(track.displayName) : {};
}

// ACC only. The season comes straight from the URL, so check its shape before
// putting it in a title.
export async function seasonMetadata(
  params: Promise<{ sim: string; season: string }>,
  build: (season: string) => Metadata,
): Promise<Metadata> {
  const { sim, season } = await params;
  if (getSimBySlug(sim)?.game !== 'ACC' || !/^S\d+(-\d+)?$/i.test(season)) return {};
  return build(season);
}
