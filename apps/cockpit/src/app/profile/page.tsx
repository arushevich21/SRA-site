import type { Metadata } from 'next';
import { createSupabaseServerClient } from '@/lib/supabase-server';
import { redirect } from 'next/navigation';
import Image from 'next/image';
import Link from 'next/link';
import SteamLinkForm from './SteamLinkForm';
import ProfileDetailsForm from './ProfileDetailsForm';
import DriverPhotoForm from './DriverPhotoForm';

export const metadata: Metadata = {
  title: 'My Profile',
  description: 'Your Sim Racing Alliance driver profile.',
};

export const dynamic = 'force-dynamic';

export default async function ProfilePage({
  searchParams,
}: {
  searchParams: Promise<{ number?: string }>;
}) {
  // A number picked on /numbers (NumberBrowser links here with ?number=N).
  // Only a plausible value prefills the field; the save action still
  // validates range and uniqueness.
  const picked = Number((await searchParams).number);
  const pickedNumber = Number.isInteger(picked) && picked >= 2 && picked <= 999 ? picked : null;

  const supabase = await createSupabaseServerClient();
  const { data: { user } } = await supabase.auth.getUser();

  if (!user) redirect('/auth/login');

  const { data: driver } = await supabase
    .from('drivers')
    .select(
      'id, display_name, avatar_url, photo_url, steam_id, steam_verified, discord_id, is_admin, first_name, last_name, short_name, country, driver_number, reserved_number, is_champion'
    )
    .eq('user_id', user.id)
    .maybeSingle();

  return (
    <section className="max-w-[1280px] mx-auto px-7 pt-14 pb-24">
      <span className="block font-mono text-[15px] tracking-[.3em] uppercase text-gold mb-5">
        — Account
      </span>
      <h1 className="font-display font-black text-[clamp(44px,6vw,80px)] uppercase leading-[.9] tracking-[-1px] text-txt mb-8">
        My Profile
      </h1>

      <div className="flex flex-wrap gap-3 mb-12">
        {/* Stats live on the public driver page; Admin Panel moved to the
            account menu in the nav. */}
        {driver?.id && (
          <Link
            href={`/drivers/${driver.id}`}
            className="inline-block font-mono text-[12px] tracking-[.2em] uppercase px-5 py-3 bg-gold text-carbon font-bold hover:bg-gold-soft transition-colors"
          >
            My Stats →
          </Link>
        )}
        <Link
          href="/numbers"
          className="inline-block font-mono text-[12px] tracking-[.2em] uppercase px-5 py-3 border border-line text-txt hover:border-gold hover:text-gold transition-colors"
        >
          Driver Numbers →
        </Link>
      </div>
      <div className="grid grid-cols-1 md:grid-cols-2 gap-6 max-w-[1280px] mb-6">
        {/* Discord identity */}
        <div className="border border-line bg-panel px-7 py-6">
          <p className="font-mono text-[11px] tracking-[.35em] uppercase text-gold mb-5">
            Discord Identity
          </p>
          <div className="flex items-center gap-4">
            {driver?.avatar_url ? (
              <Image
                src={driver.avatar_url}
                alt={driver.display_name ?? ''}
                width={56}
                height={56}
                className="rounded-full shrink-0"
              />
            ) : (
              <div className="w-14 h-14 rounded-full bg-panel-2 shrink-0" />
            )}
            <div>
              <p className="font-display font-bold text-[20px] uppercase text-txt">
                {driver?.display_name ?? user.email}
              </p>
              {driver?.discord_id && (
                <p className="font-mono text-[11px] tracking-[.2em] uppercase text-txt-3 mt-1">
                  ID {driver.discord_id}
                </p>
              )}
            </div>
          </div>
        </div>

        {/* Steam identity */}
        <div className="border border-line bg-panel px-7 py-6">
          <p className="font-mono text-[11px] tracking-[.35em] uppercase text-gold mb-5">
            Steam Identity
          </p>

          {driver?.steam_verified ? (
            <div className="mb-4">
              <p className="font-mono text-[14px] text-txt">{driver.steam_id}</p>
              <p className="font-mono text-[10px] tracking-[.25em] uppercase text-green-400 mt-1">
                ✓ Verified · used for race result matching
              </p>
            </div>
          ) : (
            <div className="mb-4">
              {driver?.steam_id && (
                <p className="font-mono text-[14px] text-txt-3 line-through">
                  {driver.steam_id}
                </p>
              )}
              <p className="font-mono text-[10px] tracking-[.25em] uppercase text-txt-3 mt-1">
                Not verified — confirm ownership through Steam
              </p>
            </div>
          )}

          <Link href="/auth/steam/login" className="nav-signin inline-block">
            <span style={{ display: 'inline-block', transform: 'skewX(9deg)' }}>
              {driver?.steam_verified ? 'Re-verify with Steam' : 'Verify with Steam'}
            </span>
          </Link>

          {/* Manual override — admins only. Regular drivers must verify via Steam. */}
          {driver?.is_admin && (
            <div className="mt-6 pt-6 border-t border-line">
              <p className="font-mono text-[10px] tracking-[.25em] uppercase text-txt-3 mb-3">
                Admin override
              </p>
              <SteamLinkForm currentSteamId={driver?.steam_id ?? null} />
            </div>
          )}
        </div>
      </div>

      <div className="border border-line bg-panel px-7 py-6 max-w-[1280px] mb-6">
        <p className="font-mono text-[11px] tracking-[.35em] uppercase text-gold mb-5">
          Broadcast Photo
        </p>
        <DriverPhotoForm photoUrl={driver?.photo_url ?? null} />
      </div>

      <div className="border border-line bg-panel px-7 py-6 max-w-[1280px]">
        <p className="font-mono text-[11px] tracking-[.35em] uppercase text-gold mb-5">
          Driver Profile
        </p>
        {(!driver?.first_name || !driver?.last_name || driver?.driver_number == null) && (
          <div className="border border-gold-deep/30 bg-gold-deep/5 px-5 py-4 mb-5">
            <p className="font-mono text-[12px] tracking-[.05em] uppercase text-gold-deep">
              Complete your profile to continue
            </p>
            <p className="font-sans text-[13px] text-txt-2 mt-1">
              Name and driver number are required before you can use the rest of the site.
            </p>
          </div>
        )}
        <ProfileDetailsForm
          // Remount when a different number is picked so defaultValue applies.
          key={pickedNumber ?? 'current'}
          firstName={driver?.first_name ?? null}
          lastName={driver?.last_name ?? null}
          shortName={driver?.short_name ?? null}
          country={driver?.country ?? null}
          driverNumber={
            driver?.is_champion ? driver.driver_number : (pickedNumber ?? driver?.driver_number ?? null)
          }
          champion={
            driver?.is_champion ? { reservedNumber: driver.reserved_number ?? null } : null
          }
        />
      </div>

      <div className="mt-10 pt-10 border-t border-line max-w-[1280px]">
        <form action="/auth/signout" method="POST">
          <button
            type="submit"
            className="font-mono text-[11px] tracking-[.15em] uppercase text-txt-3 hover:text-txt transition-colors"
          >
            Sign out
          </button>
        </form>
        <Link
          href="/"
          className="block mt-4 font-mono text-[11px] tracking-[.15em] uppercase text-txt-3 hover:text-gold transition-colors"
        >
          ← Back to home
        </Link>
      </div>
    </section>
  );
}
