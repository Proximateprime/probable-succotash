// Supabase Edge Function: stripe-webhook
// Receives Stripe webhook events and updates ct_profiles.tier after payment.
//
// Required environment variables (set in Supabase Dashboard > Settings > Secrets):
//   STRIPE_SECRET_KEY         your Stripe sk_live_... or sk_test_... key
//   STRIPE_WEBHOOK_SECRET     whsec_... from stripe.com/webhooks (your endpoint signing secret)
//   SUPABASE_URL              auto-injected by Supabase
//   SUPABASE_SERVICE_ROLE_KEY auto-injected by Supabase
//
// In Stripe Dashboard > Webhooks, add your endpoint:
//   https://<your-project-ref>.supabase.co/functions/v1/stripe-webhook
// Listen for: checkout.session.completed, checkout.session.async_payment_succeeded,
// customer.subscription.deleted
//
// This project shares its database with other apps, so CoverTrack tables use
// the ct_ prefix (ct_profiles, not profiles).
//
// Deploy with (Stripe can't send a Supabase sign-in token, so the default JWT
// check must be off; the Stripe signature check below protects the endpoint):
//   supabase functions deploy stripe-webhook --no-verify-jwt
//
// Only events tagged metadata.app = 'covertrack' (set by
// create-checkout-session) are acted on; others get a 200 and are ignored.
//
// Price ids: set the same ids here as in create-checkout-session. The tier is
// taken from the price actually paid, never from metadata alone.

import Stripe from 'https://esm.sh/stripe@14?target=deno';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2?target=deno';

const PROFILES_TABLE = 'ct_profiles';
const APP_TAG = 'covertrack';

// Must match PRICE_IDS in create-checkout-session (price id -> tier).
const PRICE_TO_TIER: Record<string, string> = {
  'price_REPLACE_hobbyist_lifetime': 'hobbyist',
  'price_REPLACE_solo_monthly': 'solo_professional',
  'price_REPLACE_solo_lifetime': 'solo_professional',
  'price_REPLACE_premium_monthly': 'premium_solo',
  'price_REPLACE_premium_lifetime': 'premium_solo',
  'price_REPLACE_large_monthly': 'individual_large_land',
  'price_REPLACE_large_lifetime': 'individual_large_land',
  'price_REPLACE_corp_monthly': 'corporate',
  'price_REPLACE_corp_lifetime': 'corporate',
};

const ALLOWED_TIERS = new Set(Object.values(PRICE_TO_TIER));

function ok(): Response {
  return new Response(JSON.stringify({ received: true }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
}

async function tierFromLineItems(sessionId: string): Promise<string | null> {
  const items = await stripe.checkout.sessions.listLineItems(sessionId, { limit: 5 });
  for (const item of items.data) {
    const priceId = item.price?.id;
    if (priceId && Object.prototype.hasOwnProperty.call(PRICE_TO_TIER, priceId)) {
      return PRICE_TO_TIER[priceId];
    }
  }
  return null;
}

const stripe = new Stripe(Deno.env.get('STRIPE_SECRET_KEY') ?? '', {
  apiVersion: '2023-10-16',
  httpClient: Stripe.createFetchHttpClient(),
});

const supabase = createClient(
  Deno.env.get('SUPABASE_URL') ?? '',
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '',
);

async function applyPaidCheckout(session: Stripe.Checkout.Session): Promise<Response | null> {
  // Delayed payment methods finish later; wait for async_payment_succeeded.
  if (session.payment_status !== 'paid' && session.payment_status !== 'no_payment_required') {
    console.log(`Checkout ${session.id} not paid yet (${session.payment_status})`);
    return null;
  }

  if (session.metadata?.app !== APP_TAG) {
    // Another app's checkout on the same Stripe account: not ours to handle.
    console.log(`Ignoring checkout ${session.id}: not a CoverTrack checkout`);
    return null;
  }

  const userId = session.metadata?.user_id ?? session.client_reference_id ?? undefined;
  if (!userId) {
    console.error('Missing user on CoverTrack checkout session:', session.id);
    return null;
  }

  let tier: string | null;
  try {
    tier = await tierFromLineItems(session.id);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    console.error('Could not read checkout line items:', message);
    // 500 so Stripe retries later.
    return new Response('Could not read line items', { status: 500 });
  }
  if (!tier || !ALLOWED_TIERS.has(tier)) {
    console.error('Checkout paid for an unknown price:', session.id);
    return null;
  }

  // Only the Corporate plan changes the role. Other plans keep the
  // user's current role.
  const update: Record<string, string> = { tier };
  if (tier === 'corporate') update.role = 'corporate_admin';

  const { error } = await supabase
    .from(PROFILES_TABLE)
    .update(update)
    .eq('id', userId);

  if (error) {
    console.error('Failed to update profile tier:', error.message);
    return new Response('DB update failed', { status: 500 });
  }

  console.log(`Updated user ${userId} to tier ${tier}`);
  return null;
}

Deno.serve(async (req: Request) => {
  const sig = req.headers.get('stripe-signature');
  const webhookSecret = Deno.env.get('STRIPE_WEBHOOK_SECRET') ?? '';

  if (!sig || !webhookSecret) {
    return new Response('Missing signature or webhook secret', { status: 400 });
  }

  const body = await req.text();

  let event: Stripe.Event;
  try {
    event = await stripe.webhooks.constructEventAsync(body, sig, webhookSecret);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return new Response(`Webhook signature verification failed: ${message}`, { status: 400 });
  }

  if (
    event.type === 'checkout.session.completed' ||
    event.type === 'checkout.session.async_payment_succeeded'
  ) {
    const failure = await applyPaidCheckout(event.data.object as Stripe.Checkout.Session);
    if (failure) return failure;
  }

  if (event.type === 'customer.subscription.deleted') {
    const subscription = event.data.object as Stripe.Subscription;
    // Set by create-checkout-session through subscription_data.metadata.
    const userId = subscription.metadata?.user_id;
    const subscribedTier = subscription.metadata?.tier;

    if (subscription.metadata?.app !== APP_TAG) {
      console.log(`Ignoring subscription ${subscription.id}: not a CoverTrack subscription`);
    } else if (!userId || !subscribedTier) {
      console.error('Cancelled subscription has no user_id or tier metadata:', subscription.id);
    } else {
      // Only downgrade when this subscription is what set the current tier.
      // Someone who has since bought a lifetime plan or another plan keeps it.
      const { data: profile, error: readError } = await supabase
        .from(PROFILES_TABLE)
        .select('tier')
        .eq('id', userId)
        .maybeSingle();
      if (readError) {
        console.error('Failed to read profile:', readError.message);
        return new Response('DB read failed', { status: 500 });
      }
      if (!profile || profile.tier !== subscribedTier) {
        console.log(`Subscription ${subscription.id} ended; current tier differs, no change`);
        return ok();
      }

      const { error: tierError } = await supabase
        .from(PROFILES_TABLE)
        .update({ tier: 'hobbyist' })
        .eq('id', userId)
        .eq('tier', subscribedTier);
      if (tierError) {
        console.error('Failed to reset tier:', tierError.message);
        return new Response('DB update failed', { status: 500 });
      }

      // A cancelled Corporate plan also ends company admin access.
      const { error: roleError } = await supabase
        .from(PROFILES_TABLE)
        .update({ role: 'hobbyist' })
        .eq('id', userId)
        .eq('role', 'corporate_admin');
      if (roleError) {
        console.error('Failed to reset role:', roleError.message);
        return new Response('DB update failed', { status: 500 });
      }

      console.log(`Subscription cancelled, reset user ${userId} to hobbyist`);
    }
  }

  return ok();
});
