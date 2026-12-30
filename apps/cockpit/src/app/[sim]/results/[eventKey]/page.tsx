import type { Metadata } from 'next';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import { getSimBySlug } from '@/content/sims';
import { getAccRaceEvent } from '@/lib/acc/race-results-store';
import { getAccTrack } from '@/lib/acc/tracks';
import { ResultsTabs } from '@/components/ResultsTabs';
import { getDriverInfoBySteamIds } from '@/lib/driver-lookup';
import { cleanServerName } from '@/lib/acc/server-name';
import { accTrackMetadata } from '@/lib/page-metadata';

export async function generateMetadata({ params }: PageProps): Promise<Metadata> {
  const { sim: slug, eventKey } = await params;
  if (slug !== 'acc') return {};
  const { sessions } = await getAccRaceEvent(decodeURIComponent(eventKey));
  const header = sessions.find((s) => s.sessionType === 'Race') ?? sessions[0];
  if (!header) return {};
  const serverName = cleanServerName(header.serverName);
  return accTrackMetadata(slug, header.track, (trackName) => ({
    title: `${trackName} Results`,
    description: `ACC session results from ${trackName}${serverName ? `, ${serverName}` : ''}.`,
  }));
}

// Single event's sessions — bounded (one race's worth of results, not
// unbounded per-track history). No documented reason for force-dynamic and
// no dynamic API dependency; switched to ISR (2026-08-25) to cut Vercel usage.
export const revalidate = 300;

type PageProps = {
  params: Promise<{ sim: string; eventKey: string }>;
};

export default async function SimResultsEventPage({ params }: PageProps) {
  const { sim: slug, eventKey } = await params;
  const sim = getSimBySlug(slug);
  // Only ACC has a race-results pipeline so far — no valid eventKey exists
  // for any other sim yet.
  if (!sim || sim.slug !== 'acc') notFound();

  // params.eventKey arrives still percent-encoded (matching the encodeURIComponent
  // used when building the link on the list page) rather than pre-decoded by
  // Next.js, so it must be decoded before it'll match the raw event_key stored
  // in Supabase.
  const { sessions, accsmLinks } = await getAccRaceEvent(decodeURIComponent(eventKey));
  if (sessions.length === 0) notFound();

  // Any session carries the same track/server/metaData — prefer the Race
  // session's, since that's the one most likely to be open by default.
  const header = sessions.find((s) => s.sessionType === 'Race') ?? sessions[0];
  const displayServerName = cleanServerName(header.serverName);
  const track = await getAccTrack(header.track);
  const trackDisplayName = track?.displayName ?? header.track;

  const driverInfo = Object.fromEntries(
    await getDriverInfoBySteamIds(
      sessions.flatMap((s) =>
        s.results.map((r) => r.currentDriverSteamId ?? r.drivers[0]?.steamId).filter((id) => !!id),
      ),
    ),
  );

  return (
    <section className="max-w-[1280px] mx-auto px-7 pt-14 pb-24">
      <Link
        href={`/${sim.slug}/results`}
        className="inline-flex items-center gap-2 font-mono text-[11px] tracking-[.2em] uppercase text-txt-3 hover:text-gold transition-colors mb-5"
      >
        ← All Results
      </Link>
      <span
        className="block font-mono text-[15px] tracking-[.3em] uppercase mb-5"
        style={{ color: 'var(--sim-accent)' }}
      >
        — Results
      </span>
      <h1 className="font-display font-black text-[clamp(36px,5vw,64px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-3">
        {trackDisplayName}
      </h1>
      {displayServerName && (
        <p className="font-sans text-sm text-txt-3 mb-1">
          {displayServerName}
        </p>
      )}
      {header.date && (
        <p className="font-mono text-[12px] text-txt-3 mb-10">
          {new Date(header.date).toLocaleDateString('en-US', {
            weekday: 'long',
            month: 'long',
            day: 'numeric',
            year: 'numeric',
          })}
        </p>
      )}

      <ResultsTabs sessions={sessions} driverInfo={driverInfo} accsmLinks={accsmLinks} />
    </section>
  );
}
