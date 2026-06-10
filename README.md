# BowlsTrack

A bowls performance tracker and selector tool for clubs and individual players.
Selectors mark each bowl during a game; the app turns that into player, team and
season analytics. Built as an offline-capable Progressive Web App (PWA) backed by
Supabase, with tiered subscriptions handled through Stripe.

## Architecture

| Layer | Tech | Location |
|-------|------|----------|
| Front end | Vanilla JS PWA (no build step) | `docs/app/tracker/` |
| Marketing site | Static HTML | `docs/` |
| Database & auth | Supabase (Postgres + RLS) | `supabase/migrations/` |
| Billing | Stripe + Supabase Edge Function | `stripe-onboarding/` |
| Hosting | GitHub Pages (serves `docs/`) | `.github/workflows/deploy.yml` |

The app is multi-tenant: every row is scoped to an `org_id`, and Row Level
Security isolates each organisation's data. Subscription tier
(`essential` / `personal` / `club` / `elite`) is stored on the organisation and
driven by Stripe webhooks.

## Project layout

```
docs/
  index.html              Marketing landing page
  app/
    signup/               Sign-up / sign-in (Supabase auth)
    tracker/              The PWA itself
      index.html          App shell
      manifest.json       PWA manifest
      sw.js               Service worker (offline caching)
      js/
        app.js            Core tracking UI & game flow
        analytics.js      Player / team / season analytics
        drills.js         Standardised drills (40-Bowl Test, etc.)
        sharing.js        Player data-sharing preferences
        supabase.js       Supabase client, auth, offline sync queue
        db.js             IndexedDB local store
        export.js         CSV export
        demo-data.js      Demo dataset
supabase/migrations/      Database schema & RLS policies
stripe-onboarding/        Stripe webhook edge function & onboarding
load_central_hub.py       One-off loader: Central Hub.xlsx -> Supabase
```

## Local development

The front end is plain static files with no build step. Serve `docs/` with any
static server, e.g.:

```bash
cd docs && python3 -m http.server 8000
# open http://localhost:8000/app/tracker/
```

The Supabase URL and **publishable (anon) key** are embedded client-side in
`docs/app/tracker/js/supabase.js` and `docs/app/signup/index.html`. These are
safe to expose; data access is governed by Row Level Security, not key secrecy.

## Database

Migrations live in `supabase/migrations/` and are applied in filename order.
Apply with the Supabase CLI (`supabase db push`) or the MCP/dashboard SQL editor.
After any schema change, run the Supabase security & performance advisors to
check for missing RLS policies.

## Billing (Stripe)

`stripe-onboarding/supabase/functions/stripe-webhook/` is a Supabase Edge
Function that listens for Stripe events (`checkout.session.completed`,
`customer.subscription.*`, `invoice.payment_failed`) and updates the
`organisations` and `subscriptions` tables. It requires these secrets:

```
STRIPE_SECRET_KEY
STRIPE_WEBHOOK_SECRET
SUPABASE_URL
SUPABASE_SERVICE_ROLE_KEY
```

Set them via `supabase secrets set`; never commit them.

## Data loader

`load_central_hub.py` is a one-off import of historical results from
`Central Hub.xlsx` into the `games` / `ends` / `deliveries` tables. It needs:

```bash
pip install -r requirements-loader.txt
export SUPABASE_URL=https://<project>.supabase.co
export SUPABASE_SERVICE_KEY=<service-role-key>
python load_central_hub.py
```

## Deployment

Pushing to `main` triggers `.github/workflows/deploy.yml`, which publishes
`docs/` to GitHub Pages.
