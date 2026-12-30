import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { getSimBySlug } from '@/content/sims';
import { accsmChampionshipIds, getStandingsKey } from '@/content/championships';
import { getChampionships } from '@/lib/championships-store';
import { ChampionshipStandingsBody } from '@/components/ChampionshipStandingsBody';
import { GameLabel } from '@/components/GameLabel';
import { simMetadata } from '@/lib/page-metadata';

export function generateMetadata({ params }: { params: Promise<{ sim: string }> }) {
  return simMetadata(params, (sim): Metadata => ({
    title: `${sim.game} Standings`,
    description: `Current Sim Racing Alliance championship standings on ${sim.displayName}.`,
  }));
}

// Standings change only when Emperor posts new race results or an admin
// uploads standings (a few times a week at most) — a 5-minute ceiling keeps
// pages cheap while admin uploads still bust the cache instantly via
// revalidatePath (see admin/standings/actions.ts). Must be a literal — Next's
// route segment config is statically extracted, not executed, so this can't
// read from process.env/CACHE_REVALIDATE or any named constant.
export const revalidate = 300;

export default async function SimStandingsPage({
  params,
  searchParams,
}: {
  params: Promise<{ sim: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { sim: slug } = await params;
  const query = await searchParams;
  const sim = getSimBySlug(slug);
  if (!sim) notFound();

  // Teased championships (e.g. Endurance) stay "coming soon" here even if a
  // standings key OR an emperor_championship_id exists — !teaserOnly gates
  // both. It used to gate only the standings-key branch, so a teaser
  // championship with emperor_championship_id already wired up ahead of
  // going live (e.g. GT3 Team Series S19) could out-rank the real active
  // one by sort_order and get shown here instead — same bug as the nav's
  // Standings dropdown (see NavBar.tsx's buildSimNav).
  // accsmChampionshipIds, not emperorChampionshipId: a multi-division series
  // has no single Emperor id (it is NULL on the row by design — see
  // 20260914_gt3_team_series_one_brand.sql), so testing that column alone
  // would drop the GT3 Team Series out of Standings entirely.
  const champ = (await getChampionships()).find(
    (c) =>
      c.game === sim.game &&
      !c.teaserOnly &&
      (accsmChampionshipIds(c).length > 0 || getStandingsKey(c)),
  );

  return (
    <section className="max-w-[1280px] mx-auto px-7 pt-14 pb-24">
      <span
        className="block font-mono text-[15px] tracking-[.3em] uppercase mb-5"
        style={{ color: 'var(--sim-accent)' }}
      >
        — <GameLabel game={sim.game} /> Standings
      </span>
      <h1 className="font-display font-black text-[clamp(44px,6vw,80px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-16">
        Standings
      </h1>

      {champ ? (
        <ChampionshipStandingsBody
          champ={champ}
          basePath={`/${slug}/standings`}
          searchParams={query}
        />
      ) : (
        <div className="border border-line/50 bg-carbon-2 px-8 py-12 text-center">
          <p className="font-mono text-[15px] tracking-[.2em] uppercase text-txt-3">
            Coming soon
          </p>
        </div>
      )}
    </section>
  );
}
