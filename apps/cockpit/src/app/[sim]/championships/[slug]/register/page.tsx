import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { getSimBySlug } from '@/content/sims';
import { getChampionships } from '@/lib/championships-store';
import { RegisterBody } from '@/app/[sim]/register/RegisterBody';
import { findChampionshipWithMyClaim, isWithdrawWindow } from '@/lib/registration-claims';
import { championshipMetadata } from '@/lib/page-metadata';

export function generateMetadata({ params }: { params: Promise<{ sim: string; slug: string }> }) {
  return championshipMetadata(params, (champ, sim): Metadata => ({
    title: `${champ.title} Registration`,
    description: `Sign up for ${champ.title} on ${sim.displayName}.`,
  }));
}

export const dynamic = 'force-dynamic';

export default async function ChampionshipRegisterPage({
  params,
}: {
  params: Promise<{ sim: string; slug: string }>;
}) {
  const { sim: simSlug, slug } = await params;
  const sim = getSimBySlug(simSlug);
  if (!sim) notFound();

  const content = (await getChampionships()).find((c) => c.game === sim.game && c.slug === slug);
  if (!content) notFound();

  // Sign-ups closed but the event is still running: an entered driver gets
  // their entry with Withdraw (see lib/registration-claims.ts).
  const withdrawOnly =
    isWithdrawWindow(content) && (await findChampionshipWithMyClaim([content])) !== undefined;

  return (
    <section className="max-w-[1280px] mx-auto px-7 pt-14 pb-24">
      <span
        className="block font-mono text-[15px] tracking-[.3em] uppercase mb-5"
        style={{ color: 'var(--sim-accent)' }}
      >
        — Register
      </span>
      <h1 className="font-display font-black text-[clamp(36px,5vw,64px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-12">
        {content.title}
      </h1>

      <RegisterBody champ={content} sim={sim} simSlug={simSlug} withdrawOnly={withdrawOnly} />
    </section>
  );
}
