import type { Metadata } from 'next';
import Link from 'next/link';
import Image from 'next/image';
import { notFound } from 'next/navigation';
import { getSimBySlug } from '@/content/sims';
import { getChampionships } from '@/lib/championships-store';
import { getChampionshipStatus, CHAMPIONSHIP_STATUS_LABELS } from '@/lib/championship-status';
import { SimHeroVideo } from '@/components/SimHeroVideo';
import { GameLabel } from '@/components/GameLabel';
import { simMetadata } from '@/lib/page-metadata';

export function generateMetadata({ params }: { params: Promise<{ sim: string }> }) {
  return simMetadata(params, (sim): Metadata => ({
    title: `${sim.displayName}`,
    description: `Sim Racing Alliance on ${sim.displayName}: championships, race calendar, standings and results.`,
  }));
}

const STATUS_DOT_CLASS: Record<string, string> = {
  concluded: 'bg-concluded',
  'coming-soon': 'bg-txt-3/40',
  upcoming: 'bg-upcoming',
  'active-open': 'bg-live',
  'active-closed': 'bg-active-closed',
};

const STATUS_TEXT_CLASS: Record<string, string> = {
  concluded: 'text-concluded',
  'coming-soon': 'text-txt-3/50',
  upcoming: 'text-upcoming',
  'active-open': 'text-live',
  'active-closed': 'text-active-closed',
};

const ROADMAP_STEPS = [
  {
    step: '01',
    title: 'Join Discord',
    body: 'Our Discord server is where everything happens — announcements, sign-ups, race briefings, and community chat.',
    cta: { label: 'Join Discord', href: 'https://discord.gg/SimRacingAlliance', external: true },
  },
  {
    step: '02',
    title: 'Register',
    body: 'Sign up for the championship you want to race in. Check the requirements, pick your class, and get on the entry list.',
    cta: { label: 'Register', href: '/register', external: false },
  },
  {
    step: '03',
    title: 'Qualify',
    body: 'Meet the qualifying requirements for your series — hot laps, stint times, or pre-qualification events depending on the championship.',
    cta: null,
  },
  {
    step: '04',
    title: 'Race',
    body: 'Show up on race night, attend the drivers briefing, compete clean and climb the standings. Every race counts toward the championship.',
    cta: null,
  },
];

export default async function SimOverviewPage({
  params,
}: {
  params: Promise<{ sim: string }>;
}) {
  const { sim: slug } = await params;
  const sim = getSimBySlug(slug);
  if (!sim) notFound();

  const champs = (await getChampionships()).filter((c) => c.game === sim.game);
  const activeChamps = champs.filter((c) => c.schedule.length > 0 && !c.teaserOnly);
  const upcomingChamps = champs.filter((c) => c.schedule.length === 0 || c.teaserOnly);
  const allChamps = [...activeChamps, ...upcomingChamps];
  const simAccent = sim.accentColor;

  return (
    <>
      {/* ── HERO VIDEO ─────────────────────────────────────────────── */}
      <section className="relative w-full h-[70vh] min-h-[400px] max-h-[700px] overflow-hidden">
        {sim.heroVideo && (
          <SimHeroVideo src={sim.heroVideo.src} poster={sim.heroVideo.poster} />
        )}
        <div className="absolute inset-0 bg-gradient-to-t from-carbon via-carbon/40 to-transparent" />
        <div className="absolute inset-0 bg-gradient-to-r from-carbon/60 to-transparent" />

        <div className="relative z-10 h-full flex flex-col justify-end max-w-[1280px] mx-auto px-5 sm:px-7 pb-12">
          <span
            className="font-mono text-[12px] tracking-[.3em] uppercase mb-3"
            style={{ color: simAccent }}
          >
            <GameLabel game={sim.game} />
          </span>
          <h1 className="font-display font-black text-[clamp(40px,6vw,72px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-3">
            <GameLabel game={sim.displayName} />
          </h1>
          {/* Single line on desktop by design; on narrow screens it must wrap
              rather than run off the edge (body is overflow-x-hidden, so an
              unwrapped line is silently clipped). */}
          <p className="font-sans text-[15px] sm:text-[16px] text-txt-2 leading-relaxed sm:whitespace-nowrap">
            {sim.tagline}
          </p>
        </div>
      </section>

      {/* ── EVENTS ─────────────────────────────────────────────────── */}
      {allChamps.length > 0 && (
        <section className="border-t border-line">
          <div className="max-w-[1280px] mx-auto px-5 sm:px-7 py-24">
            <span
              className="block font-mono text-[11px] tracking-[.35em] uppercase mb-3"
              style={{ color: simAccent }}
            >
              Events
            </span>
            <h2 className="font-display font-black text-[clamp(28px,4vw,48px)] uppercase leading-[.92] tracking-[-0.5px] text-txt mb-10">
              Select Your Event
            </h2>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-5">
              {allChamps.map((champ) => {
                const status = getChampionshipStatus(champ);
                return (
                  <Link
                    key={champ.slug}
                    href={`/${slug}/championships/${champ.slug}`}
                    className="group relative flex flex-col overflow-hidden border border-line bg-panel transition-colors hover:border-gold/60 hover:bg-panel-2"
                    style={{ clipPath: 'polygon(0 0, 100% 0, 100% 100%, 14px 100%, 0 calc(100% - 14px))' }}
                  >
                    <div
                      className="absolute left-0 top-0 bottom-0 w-[3px] transition-[width] group-hover:w-[5px]"
                      style={{ backgroundColor: simAccent }}
                    />
                    <div className="px-5 sm:px-7 py-6 flex gap-4 sm:gap-6 items-center flex-1">
                      {champ.logo && (
                        <Image
                          src={champ.logo}
                          alt={champ.title}
                          width={400}
                          height={400}
                          className="w-[70px] h-[70px] sm:w-[100px] sm:h-[100px] shrink-0 object-contain"
                        />
                      )}
                      <div className="min-w-0 flex-1">
                        {/* The full title always shows on a single line (never
                            truncated or wrapped): its wrapper is a container
                            and the font scales down from 20px only when the
                            card is too narrow for the longest titles. Status
                            is pinned right on the same line from `sm` up; on
                            phones it drops below so the title keeps the full
                            card width instead of scaling down to nothing. The
                            tag row sits on its own line beneath and wraps. */}
                        <div className="mb-2">
                          <div className="flex flex-col sm:flex-row sm:items-center gap-1.5 sm:gap-2">
                            <div className="flex-1 min-w-0 @container">
                              <h3 className="font-display font-bold text-[min(20px,5.8cqw)] uppercase leading-tight text-txt whitespace-nowrap">
                                {champ.title}
                              </h3>
                            </div>
                            <span className="flex items-center gap-1 whitespace-nowrap shrink-0">
                              <span
                                className={['w-[6px] h-[6px] rounded-full', STATUS_DOT_CLASS[status]].join(' ')}
                                style={status === 'active-open' ? { animation: 'live-pulse 1.8s infinite' } : undefined}
                              />
                              <span className={['font-mono text-[10px] tracking-[.15em] uppercase', STATUS_TEXT_CLASS[status]].join(' ')}>
                                {CHAMPIONSHIP_STATUS_LABELS[status]}
                              </span>
                            </span>
                          </div>
                          <span className="mt-2 flex flex-wrap items-center gap-x-2 gap-y-1.5">
                            <span
                              className="font-mono text-[11px] tracking-[.25em] uppercase px-2 py-[1px] border whitespace-nowrap"
                              style={{
                                color: simAccent,
                                borderColor: `${simAccent}40`,
                              }}
                            >
                              {champ.classTag}
                            </span>
                            {champ.formatTag && (
                              <span className="font-mono text-[11px] tracking-[.25em] uppercase text-txt-3 px-2 py-[1px] border border-line whitespace-nowrap">
                                {champ.formatTag}
                              </span>
                            )}
                            {champ.eventType === 'exhibition' && (
                              <span className="font-mono text-[11px] tracking-[.25em] uppercase text-txt-3 px-2 py-[1px] border border-line whitespace-nowrap">
                                Exhibition
                              </span>
                            )}
                          </span>
                        </div>
                        <p className="font-mono text-[11px] tracking-[.15em] uppercase text-txt-3">
                          {status === 'coming-soon'
                            ? 'Coming Soon'
                            : `${champ.schedule.length} ${champ.schedule.length === 1 ? 'Round' : 'Rounds'}`}
                        </p>
                      </div>
                    </div>
                    <div className="px-5 sm:px-7 py-3 border-t border-line/60 flex items-center justify-end">
                      <span className="font-mono text-[11px] tracking-[.2em] uppercase text-gold group-hover:text-gold-soft transition-colors flex items-center gap-2">
                        View Event →
                      </span>
                    </div>
                  </Link>
                );
              })}
            </div>
          </div>
        </section>
      )}

      {/* ── HOW TO RACE ROADMAP ────────────────────────────────────── */}
      <section className="border-t border-line">
        <div className="max-w-[1280px] mx-auto px-7 py-24">
          <span
            className="block font-mono text-[11px] tracking-[.35em] uppercase mb-3"
            style={{ color: simAccent }}
          >
            Getting Started
          </span>
          <h2 className="font-display font-black text-[clamp(28px,4vw,48px)] uppercase leading-[.92] tracking-[-0.5px] text-txt mb-12">
            How Do I Race?
          </h2>

          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-5">
            {ROADMAP_STEPS.map((step, i) => (
              <div
                key={step.step}
                className="relative border border-line bg-panel px-6 py-6"
              >
                <span
                  className="block font-mono text-[28px] font-bold leading-none mb-4"
                  style={{ color: simAccent }}
                >
                  {step.step}
                </span>
                <h3 className="font-display font-bold text-[18px] uppercase leading-none mb-3 text-txt">
                  {step.title}
                </h3>
                <p className="font-sans text-[14px] text-txt leading-relaxed mb-4">
                  {step.step === '04' ? (
                    <>
                      Show up on race night, attend the drivers briefing, compete{' '}
                      <span className="shake" style={{ color: simAccent }}>clean</span>{' '}
                      and climb the standings. Every race counts toward the championship.
                    </>
                  ) : (
                    step.body
                  )}
                </p>
                {step.cta && (
                  step.cta.external ? (
                    <a
                      href={step.cta.href}
                      target="_blank"
                      rel="noopener noreferrer"
                      className="font-mono text-[11px] tracking-[.15em] uppercase transition-colors hover:text-txt"
                      style={{ color: simAccent }}
                    >
                      {step.cta.label} →
                    </a>
                  ) : (
                    <Link
                      href={`/${slug}${step.cta.href}`}
                      className="font-mono text-[11px] tracking-[.15em] uppercase transition-colors hover:text-txt"
                      style={{ color: simAccent }}
                    >
                      {step.cta.label} →
                    </Link>
                  )
                )}

                {i < ROADMAP_STEPS.length - 1 && (
                  <span className="hidden lg:block absolute top-1/2 -right-[14px] text-line-2 text-[18px] -translate-y-1/2 select-none">
                    →
                  </span>
                )}
              </div>
            ))}
          </div>
        </div>
      </section>
    </>
  );
}
