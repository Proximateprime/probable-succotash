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
// Deploy with:
//   supabase functions deploy stripe-webhook

import Stripe from 'https://esm.sh/stripe@14?target=deno';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2?target=deno';

const PROFILES_TABLE = 'ct_profiles';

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

  const userId = session.metadata?.user_id ?? session.client_reference_id ?? undefined;
  const tier = session.metadata?.tier;

  if (!userId || !tier) {
    console.error('Missing metadata on checkout session:', session.id);
    return new Response('Missing metadata', { status: 400 });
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

    if (!userId) {
      console.error('Cancelled subscription has no user_id metadata:', subscription.id);
    } else {
      const { error: tierError } = await supabase
        .from(PROFILES_TABLE)
        .update({ tier: 'hobbyist' })
        .eq('id', userId);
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

  return new Response(JSON.stringify({ received: true }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
});
