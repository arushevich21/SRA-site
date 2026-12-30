import type { Metadata } from 'next';
import { type ReactNode } from 'react';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import type { ChampionshipContent } from '@/content/championships';
import { getSimBySlug } from '@/content/sims';
import { getChampionships } from '@/lib/championships-store';
import {
  claimKey,
  findChampionshipWithMyClaim,
  findMyClaimKeys,
  isWithdrawWindow,
} from '@/lib/registration-claims';
import { RegisterBody } from './RegisterBody';
import { simMetadata } from '@/lib/page-metadata';

export function generateMetadata({ params }: { params: Promise<{ sim: string }> }) {
  return simMetadata(params, (sim): Metadata => ({
    title: `${sim.game} Registration`,
    description: `Sign up for Sim Racing Alliance events on ${sim.displayName}.`,
  }));
}

export const dynamic = 'force-dynamic';

type Props = { params: Promise<{ sim: string }> };

export default async function RegisterPage({ params }: Props) {
  const { sim: simSlug } = await params;
  const sim = getSimBySlug(simSlug);
  if (!sim) notFound();

  const champs = (await getChampionships()).filter((c) => c.game === sim.game && c.registrationKey);
  const allOpen = champs.filter((c) => c.registrationOpen);

  // More than one event open at once (e.g. Endurance and LIAW): this page used
  // to show only the first, so the rest were unreachable from it. List them
  // all instead, plus any closed one the driver can still withdraw from, and
  // send each to its own /championships/{slug}/register page.
  if (allOpen.length > 1) {
    const withdrawable = champs.filter((c) => !c.registrationOpen && isWithdrawWindow(c));
    const mine = await findMyClaimKeys([...allOpen, ...withdrawable]);
    const events = [...allOpen, ...withdrawable.filter((c) => mine.has(claimKey(c)))];
    return (
      <Shell sim={sim} title="Register">
        <EventPicker events={events} mine={mine} simSlug={simSlug} accent={sim.accentColor} />
      </Shell>
    );
  }

  const open = allOpen[0];
  // Once sign-ups close, a registered driver still needs this page: it is the
  // only place they can withdraw. Without it, a driver who can't make the race
  // has to ask an admin, who then edits the ACCSM grid by hand — and the next
  // entrylist push either overwrites that edit or refuses to touch the grid.
  const closedWithMine = open ? undefined : await findChampionshipWithMyClaim(champs.filter(isWithdrawWindow));
  const champ = open ?? closedWithMine;

  return (
    <Shell sim={sim} title={champ?.title ?? 'Register'}>
      <RegisterBody champ={champ} sim={sim} simSlug={simSlug} withdrawOnly={!open && !!closedWithMine} />
    </Shell>
  );
}

function Shell({
  sim,
  title,
  children,
}: {
  sim: { accentColor: string };
  title: string;
  children: ReactNode;
}) {
  return (
    <section className="max-w-[1280px] mx-auto px-7 pt-14 pb-24">
      <span
        className="block font-mono text-[15px] tracking-[.3em] uppercase mb-5"
        style={{ color: sim.accentColor }}
      >
        — Register
      </span>
      <h1 className="font-display font-black text-[clamp(44px,6vw,80px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-16">
        {title}
      </h1>
      {children}
    </section>
  );
}

function EventPicker({
  events,
  mine,
  simSlug,
  accent,
}: {
  events: ChampionshipContent[];
  mine: Set<string>;
  simSlug: string;
  accent: string;
}) {
  return (
    <div>
      <p className="font-mono text-[13px] text-txt-3 mb-8">
        Registration is open for {events.filter((e) => e.registrationOpen).length} events. Choose one.
      </p>
      <ul className="flex flex-col gap-4">
        {events.map((e) => {
          const entered = mine.has(claimKey(e));
          const tags = [e.classTag, e.formatTag].filter(Boolean);
          return (
            <li key={e.slug}>
              <Link
                href={`/${simSlug}/championships/${e.slug}/register`}
                className="group flex items-center gap-6 flex-wrap border border-line bg-carbon-2 px-6 py-5 hover:border-gold/60 transition-colors"
              >
                <div className="min-w-0 flex-1">
                  <div className="flex items-center gap-2 flex-wrap mb-1">
                    <span className="font-display font-bold text-[22px] uppercase leading-tight text-txt">
                      {e.title}
                    </span>
                    {tags.map((t) => (
                      <span
                        key={t}
                        className="font-mono text-[10px] tracking-[.2em] uppercase text-txt-3 border border-line px-1.5 py-[1px]"
                      >
                        {t}
                      </span>
                    ))}
                  </div>
                  {(e.raceDays || e.raceFormat) && (
                    <p className="font-mono text-[12px] text-txt-3">
                      {[e.raceDays, e.raceFormat].filter(Boolean).join(' · ')}
                    </p>
                  )}
                </div>
                <div className="flex items-center gap-4 shrink-0">
                  {entered ? (
                    <span className="font-mono text-[11px] tracking-[.2em] uppercase" style={{ color: accent }}>
                      {e.registrationOpen ? 'Entered' : 'Entered · sign-ups closed'}
                    </span>
                  ) : null}
                  <span className="font-mono text-[12px] tracking-[.2em] uppercase text-gold group-hover:text-gold-soft">
                    {entered ? 'View entry →' : 'Register →'}
                  </span>
                </div>
              </Link>
            </li>
          );
        })}
      </ul>
    </div>
  );
}
