import type { MetadataRoute } from 'next';

// Advisory only: well-behaved crawlers follow this, scrapers ignore it. It is
// not access control, and abusive traffic is a job for the Vercel Firewall.
//
// /wrapped is deliberately absent. Its share pages carry a noindex tag, which a
// crawler can only see if it may fetch the page, and link-preview bots need to
// read their Open Graph tags.
export default function robots(): MetadataRoute.Robots {
  return {
    rules: {
      userAgent: '*',
      disallow: [
        '/admin',
        '/api/',
        '/auth/',
        '/overlay/',
        '/profile',
        // One page per pair of drivers, so the URL space grows quadratically.
        '/drivers/*/vs',
      ],
    },
  };
}
