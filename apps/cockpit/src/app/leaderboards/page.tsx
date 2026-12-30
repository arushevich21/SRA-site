import type { Metadata } from 'next';

export const metadata: Metadata = {
  title: 'Leaderboards',
  description:
    'Sim Racing Alliance lap time leaderboards.',
};

export default function LeaderboardsPage() {
  return (
    <section className="max-w-[1280px] mx-auto px-7 pt-14 pb-24">
      <span className="block font-mono text-[15px] tracking-[.3em] uppercase text-gold mb-5">
        — Leaderboards
      </span>
      <h1 className="font-display font-black text-[clamp(44px,6vw,80px)] uppercase leading-[.9] tracking-[-1px] text-txt">
        Leaderboards
      </h1>
      <p className="mt-6 font-mono text-[12px] tracking-[.2em] uppercase text-txt-3">
        Coming soon.
      </p>
    </section>
  );
}
