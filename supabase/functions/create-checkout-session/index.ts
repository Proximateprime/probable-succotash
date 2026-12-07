// Supabase Edge Function: create-checkout-session
// Creates a Stripe Checkout Session for the signed-in user and returns its URL.
//
// Required environment variables (set in Supabase Dashboard > Settings > Secrets):
//   STRIPE_SECRET_KEY   your Stripe sk_live_... or sk_test_... key
//   APP_URL             https base URL for the pages Stripe returns to after
//                       checkout, e.g. https://example.com/ (must be https)
//   SUPABASE_URL        auto-injected by Supabase
//   SUPABASE_ANON_KEY   auto-injected by Supabase
//
// The user is taken from the caller's JWT (Authorization header). Any
// user_id or user_email in the request body is ignored.
//
// Deploy with:
//   supabase functions deploy create-checkout-session

import Stripe from 'https://esm.sh/stripe@14?target=deno';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2?target=deno';

const stripe = new Stripe(Deno.env.get('STRIPE_SECRET_KEY') ?? '', {
  apiVersion: '2023-10-16',
  httpClient: Stripe.createFetchHttpClient(),
});

const supabase = createClient(
  Deno.env.get('SUPABASE_URL') ?? '',
  Deno.env.get('SUPABASE_ANON_KEY') ?? '',
  { auth: { persistSession: false, autoRefreshToken: false } },
);

// Map plan+period to your real Stripe Price IDs from the dashboard.
// Fill these in after creating Products/Prices in stripe.com/products
const PRICE_IDS: Record<string, string> = {
  'hobbyist|lifetime':             'price_REPLACE_hobbyist_lifetime',
  'solo_professional|monthly':     'price_REPLACE_solo_monthly',
  'solo_professional|lifetime':    'price_REPLACE_solo_lifetime',
  'premium_solo|monthly':          'price_REPLACE_premium_monthly',
  'premium_solo|lifetime':         'price_REPLACE_premium_lifetime',
  'individual_large_land|monthly': 'price_REPLACE_large_monthly',
  'individual_large_land|lifetime':'price_REPLACE_large_lifetime',
  'corporate|monthly':             'price_REPLACE_corp_monthly',
  'corporate|lifetime':            'price_REPLACE_corp_lifetime',
};

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

/// Returns APP_URL with a trailing slash, or null if it is missing or not https.
function httpsAppUrl(): string | null {
  const raw = (Deno.env.get('APP_URL') ?? '').trim();
  if (!raw) return null;
  try {
    const url = new URL(raw);
    if (url.protocol !== 'https:') return null;
    return raw.endsWith('/') ? raw : `${raw}/`;
  } catch {
    return null;
  }
}

Deno.serve(async (req: Request) => {
  if (req.method !== 'POST') {
    return new Response('Method not allowed', { status: 405 });
  }

  const authHeader = req.headers.get('Authorization') ?? '';
  const token = authHeader.replace(/^Bearer\s+/i, '').trim();
  if (!token) {
    return json({ error: 'Missing Authorization header' }, 401);
  }

  // Who is paying comes from the verified JWT, never from the body.
  const { data: userData, error: userError } = await supabase.auth.getUser(token);
  const user = userData?.user;
  if (userError || !user) {
    return json({ error: 'Not signed in' }, 401);
  }

  let body: { tier?: string; billing_period?: string };
  try {
    body = await req.json();
  } catch {
    return json({ error: 'Invalid JSON body' }, 400);
  }

  const tier = body.tier;
  const billing_period = body.billing_period;
  if (!tier || !billing_period) {
    return json({ error: 'Missing required fields' }, 400);
  }

  const priceKey = `${tier}|${billing_period}`;
  const priceId = PRICE_IDS[priceKey];
  if (!priceId || priceId.startsWith('price_REPLACE')) {
    return json({ error: `Stripe price not configured for: ${priceKey}` }, 400);
  }

  const appUrl = httpsAppUrl();
  if (!appUrl) {
    console.error('APP_URL is missing or is not an https URL');
    return json({ error: 'Checkout is not set up yet. Please try again later.' }, 500);
  }

  const mode = billing_period === 'monthly' ? 'subscription' : 'payment';
  // app tags this checkout as CoverTrack's, so the webhook can ignore other
  // apps' payments if they share the Stripe account.
  const metadata = { app: 'covertrack', user_id: user.id, tier, billing_period };

  try {
    const session = await stripe.checkout.sessions.create({
      mode,
      line_items: [{ price: priceId, quantity: 1 }],
      customer_email: user.email ?? undefined,
      client_reference_id: user.id,
      metadata,
      // The webhook reads these when a subscription is cancelled.
      ...(mode === 'subscription'
        ? { subscription_data: { metadata: { app: 'covertrack', user_id: user.id, tier } } }
        : {}),
      success_url: `${appUrl}payment-success?session_id={CHECKOUT_SESSION_ID}`,
      cancel_url: `${appUrl}payment-cancelled`,
    });

    return json({ url: session.url }, 200);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    console.error('Stripe checkout session failed:', message);
    return json({ error: 'Could not start checkout' }, 500);
  }
});
