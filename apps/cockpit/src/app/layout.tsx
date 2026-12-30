import type { Metadata, Viewport } from 'next';
import { Hanken_Grotesk, Saira_Condensed, JetBrains_Mono } from 'next/font/google';
import './globals.css';
import NavBar from '@/components/NavBar';
import { SponsorsCarousel } from '@/components/SponsorsCarousel';
import { Footer } from '@/components/Footer';
import { WrappedPrompt } from '@/components/wrapped/WrappedPrompt';
import { getChampionshipsDaily } from '@/lib/championships-store';

const hanken = Hanken_Grotesk({
  subsets: ['latin'],
  variable: '--font-hanken',
  display: 'swap',
});

const saira = Saira_Condensed({
  subsets: ['latin'],
  weight: ['500', '600', '700', '800', '900'],
  variable: '--font-saira',
  display: 'swap',
});

const mono = JetBrains_Mono({
  subsets: ['latin'],
  variable: '--font-jetbrains',
  display: 'swap',
  // Data only (lap times, counts) — not worth competing with the display and
  // body faces for first-paint bandwidth. Still loads, just not preloaded.
  preload: false,
});

// Run server code next to the database. Supabase lives in us-west-2
// (Oregon); Vercel's default region is iad1 (Washington DC), which put every
// query a page makes on a cross-country round trip. pdx1 is Portland.
// Child layouts/pages inherit this.
export const preferredRegion = 'pdx1';

export const metadata: Metadata = {
  metadataBase: new URL('https://www.simracingalliance.com'),
  title: {
    default: 'Sim Racing Alliance',
    template: '%s · Sim Racing Alliance',
  },
  description:
    'A North American, PC-based sim racing league running championships on Assetto Corsa Competizione, Le Mans Ultimate, iRacing and Assetto Corsa Evo.',
  // No title or description here: Next fills them in from each page's own.
  openGraph: {
    type: 'website',
    siteName: 'Sim Racing Alliance',
    images: [{ url: '/og-default.png', width: 1200, height: 630, alt: 'Sim Racing Alliance' }],
  },
  twitter: { card: 'summary_large_image' },
};

// Phone browser chrome (status bar / toolbar) matches the carbon background.
export const viewport: Viewport = {
  themeColor: '#0a0b0e',
  colorScheme: 'dark',
};

export default async function RootLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  // Powers the per-sim championship dropdowns in the nav. Falls back to seed
  // content if the DB is unreachable/unseeded (see championships-store.ts).
  const championships = await getChampionshipsDaily();

  return (
    <html
      lang="en"
      className={`${hanken.variable} ${saira.variable} ${mono.variable}`}
    >
      <body className="bg-carbon text-txt font-sans antialiased overflow-x-hidden min-h-screen flex flex-col">
        <a href="#main" className="skip-link">
          Skip to content
        </a>
        <NavBar championships={championships} />
        <main id="main" tabIndex={-1} className="pt-[76px] flex-1 outline-none">
          {children}
        </main>
        <SponsorsCarousel />
        <Footer />
        <WrappedPrompt />
      </body>
    </html>
  );
}
