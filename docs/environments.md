# Environments: which database is used where

| Where | Branch | Supabase project | Clerk | Data |
|---|---|---|---|---|
| Live site | `main` (Vercel Production) | **envolve** | development instance (a production instance with the own domain comes later) | the pilot's real teachers and students |
| Vercel previews | every other branch | **envolve-dev** | same | test accounts and sample data only |
| `npm run dev` | your local folder | **envolve-dev** (`.env.local`) | same | same |
| GitHub CI | every push | a throwaway local Supabase | none (tests set the token claims themselves) | made up by the tests |

## How a database change reaches the live site

1. Write the migration in `supabase/migrations/<yyyymmddhhmmss>_<name>.sql`,
   safe to run twice, with a pgTAP test in `supabase/tests`.
2. Push. CI builds a database from all migrations and runs the tests.
3. Run the new file on **envolve-dev** (SQL Editor, or
   `npx supabase@3.4.0 db push` when linked to envolve-dev), then try the
   Vercel preview.
4. After the merge into `main`, run the same file on the live **envolve**
   project.

## Setting up envolve-dev (once)

1. Supabase → New project: name `envolve-dev`, region Central EU (Frankfurt),
   free plan. Keep the database password in a password manager.
2. SQL Editor: run `supabase/migrations/20261001000000_baseline.sql`, then
   every later file in `supabase/migrations` in order, then `supabase/seed.sql`.
3. Authentication → Sign In / Providers → Third-Party Auth → Add Clerk, with
   the same Clerk domain as the live project (Clerk dashboard → Configure →
   Integrations → Supabase).
4. Project Settings → Data API: turn off "Automatically expose new tables"
   (as on the live project).
5. Vercel → Settings → Environment Variables: for **Preview** and
   **Development** only, set `NEXT_PUBLIC_SUPABASE_URL`,
   `NEXT_PUBLIC_SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` to the
   envolve-dev values. Production keeps the live values.
6. `.env.local`: the same three values from envolve-dev.

The Vapi assistants send their webhooks (safety reports, end-of-call reports)
to the live site's address. A lesson started on a preview or on localhost is
registered in envolve-dev, so on the live site its reports belong to no
known call: its minutes show up on the live admin counter as calls not
started by eNvolve lessons. Expect a few of those while testing; the
browser's copy of a safety report still reaches envolve-dev.
