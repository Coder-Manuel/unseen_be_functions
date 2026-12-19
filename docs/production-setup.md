# Setting up the production project

`unseen` (`flnxbztchohcmsassnkx`) is the staging project. Production is a separate Supabase project built from the same repo. This guide builds it from empty, then fixes staging's migration history to match.

The schema starts from `supabase/migrations/20261218000000_production_baseline.sql`, a dump of staging taken on 2026-12-19 plus the pieces a schema dump leaves out: auth triggers, storage buckets and policies, the realtime publication and cron jobs. The migrations it replaces are kept in `supabase/migrations_archive` for reference. The CLI ignores that folder.

## 1. Create the project

In the dashboard, create a new project in the same region as staging (`eu-west-1`, Ireland) on Postgres 17. Keep the database password in your password manager.

## 2. Build the schema

```bash
supabase link --project-ref <prod-ref>
```

```bash
supabase db push
```

`db push` applies the baseline, then every later migration in `supabase/migrations`.

## 3. Vault secrets

The database calls edge functions (payouts, push, ending LiveKit rooms) through `pg_net`. It reads the URL and a service token from Vault. Run this in the SQL editor:

```sql
select vault.create_secret('https://<prod-ref>.supabase.co', 'app_supabase_url');
select vault.create_secret('<service token>', 'service_api_key');
```

The service token is an HS256 JWT signed with the production `UNSEEN_FN_KEY` (step 5), with issuer `unseen-internal` and claim `role: "service"`. To make one:

```bash
deno eval 'import * as jose from "jsr:@panva/jose@6"; console.log(await new jose.SignJWT({ role: "service" }).setProtectedHeader({ alg: "HS256" }).setIssuer("unseen-internal").sign(new TextEncoder().encode(Deno.env.get("UNSEEN_FN_KEY"))))'
```

Run it with `UNSEEN_FN_KEY` set in the environment.

## 4. Auth

Copy staging's settings from the dashboard:

- **Providers:** email and password, Google (iOS, Android and web client IDs), and Apple (bundle ID `com.zuru.ios`, Services ID, key).
- **URL configuration:** site URL and redirect URLs.
- **SMTP:** a production sender, such as `no-reply@zuruworld.com`.
- **Hooks:** if staging has the custom access token hook on, point it at `public.custom_access_token_hook`.

## 5. Edge functions

Put the production values in `supabase/functions/.env.prod`. Don't commit it. Then set them:

```bash
supabase secrets set --env-file supabase/functions/.env.prod
```

| Secret | What |
| --- | --- |
| `UNSEEN_FN_KEY` | Signs internal service tokens (step 3) |
| `SB_JWT_ISSUER` | `https://<prod-ref>.supabase.co/auth/v1` |
| `FIREBASE_SERVICE_ACCOUNT` | Service account JSON of the production Firebase project |
| `LIVEKIT_URL`, `LIVEKIT_API_KEY`, `LIVEKIT_API_SECRET` | Production LiveKit project |
| `RECORDINGS_BUCKET`, `RECORDINGS_S3_ENDPOINT`, `RECORDINGS_S3_REGION`, `RECORDINGS_S3_ACCESS_KEY`, `RECORDINGS_S3_SECRET` | S3 access to the production `recordings` bucket (Storage > S3 connection) |
| `INTASEND_BASE_URL`, `INTASEND_PUBLIC_KEY`, `INTASEND_SECRET_KEY`, `INTASEND_WEBHOOK_CHALLENGE`, `INTASEND_REDIRECT_URL` | IntaSend live account |
| `MPESA_BASE_URL`, `MPESA_CONSUMER_KEY`, `MPESA_CONSUMER_SECRET`, `MPESA_SHORTCODE`, `MPESA_PASSKEY`, `MPESA_TRANSACTION_TYPE`, `MPESA_CALLBACK_SECRET` | Daraja production app |

The platform provides `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` on its own.

Deploy every function. The `verify_jwt` settings come from `config.toml`:

```bash
supabase functions deploy
```

Then point each provider's webhook at the new project:

| Provider | URL |
| --- | --- |
| IntaSend | `https://<prod-ref>.supabase.co/functions/v1/intasend-webhook` |
| M-Pesa (Daraja) | `https://<prod-ref>.supabase.co/functions/v1/mpesa-callback` |
| LiveKit | `https://<prod-ref>.supabase.co/functions/v1/livekit-webhook` |

## 6. App settings

`public.app_config` starts empty. Insert the production values for:

- `mission_pricing`
- `live_request_payment`
- `platform_commission`
- `guide_payouts`

Use staging's rows as the template. Staging still has test prices such as KES 3–5. For `guide_payouts`, set `payouts_since` to the launch date.

## 7. Point the app at it

The mobile app reads its backend from the file passed at build time. Create `.env.prod` with the production `SUPABASE_URL` and `SUPABASE_ANON_KEY`, and the production Firebase, Mixpanel and Google Maps keys. Then build:

```bash
flutter build ipa --dart-define=env=prod --dart-define-from-file=.env.prod
```

```bash
flutter build appbundle --dart-define=env=prod --dart-define-from-file=.env.prod
```

## 8. Fix staging's migration history

Staging recorded the migrations that now live in `migrations_archive`. Mark them reverted and the baseline applied, so `db push` to staging only sends what's new:

```bash
supabase link --project-ref flnxbztchohcmsassnkx
```

```bash
supabase migration repair --status reverted 20261018120000 20261018120100 20261018130000 20261018140000 20261018150000 20261018160000 20261022120000 20261022140000 20261028120000 20261029120000 20261031120000 20261125120000 20261125140000 20261125150000 20261216120000 20261216120100 20261216120150 20261216120200 20261216120300 20261216130000 20261217161800
```

```bash
supabase migration repair --status applied 20261218000000
```

Check with `supabase migration list`. Local and remote should match up to the baseline, followed by any migrations not yet pushed.
