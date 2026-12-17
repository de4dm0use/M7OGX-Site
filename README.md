# Perez Darts — Virtual Simulator

A static, GitHub Pages-friendly darts fixtures, scores and virtual prediction simulator.

## Important: no real money
**THIS IS A VIRTUAL SIMULATOR ONLY. NO REAL MONEY, DEPOSITS, WITHDRAWALS OR CASH PRIZES.**
The £10 starting balance is fictional and has no monetary value. The site does not connect to bookmakers, accept payments, or place real bets.

## Features
- £10 virtual starting balance
- Supabase accounts with cross-device virtual balance and bet history
- Virtual singles bet slip and potential-return calculator
- Manual settlement for entertainment/testing only
- Redeem codes for virtual credits or balance resets
- Live darts fixtures and scores from the Live2Sport public API, when available
- Responsive mobile-friendly layout

## Live data and odds
The page requests darts fixtures from Live2Sport's public API. The feed may return no live matches when none are being played, and it may not provide odds for every match. The simulator must show that honestly rather than inventing scores or prices. Any preloaded example prices are reference snapshots, not live bookmaker prices.

Live2Sport API documentation: https://live2sport.com/sports-api.php

## Supabase setup
The canonical database schema is in `supabase/migrations/`. The migration folder contains the virtual profile/bet schema and the redeem-code system. The migration timestamps preserve the existing remote migration history. The root-level `supabase-setup.sql` and `supabase-codes-migration.sql` are manual SQL Editor copies for users who prefer dashboard setup.

### Automatic database migrations
The GitHub Actions workflow `.github/workflows/supabase-migrations.yml` applies new migration files whenever they are pushed to `main`.

Add these three repository Actions secrets under **Settings → Secrets and variables → Actions**:
- `SUPABASE_ACCESS_TOKEN`: a Supabase personal access token
- `SUPABASE_DB_PASSWORD`: the database password for this project
- `SUPABASE_PROJECT_ID`: the project reference from the Supabase dashboard URL

The workflow uses the Supabase CLI and applies only migrations not already recorded in the remote migration history. Do not put the service-role key or database password in browser JavaScript.

## Deploy
GitHub Pages serves `index.html` directly. A push to `main` triggers the Pages deployment workflow.

## Player usernames
Signed-in players can change their public leaderboard username from **Account & Codes**. Usernames must be 3–20 characters and use letters, numbers, underscores or hyphens. Names are unique regardless of letter case.

## Hourly result checks and email replies

The hourly GitHub Actions worker checks pending virtual bets against the Live2Sport results feed. A separate GitHub Actions worker checks for pending administrator result requests every five minutes and asks Supabase to send them through Resend. Reply to the email with just:
- `WIN` — the first named player beat the second.
- `LOSE` — the second named player beat the first.

Resend inbound email forwards the reply to a second Supabase Edge Function. It checks the sender, the one-use match code in the subject and the first line of the reply before settling virtual bets. The Apps Script setup is no longer used.

### Resend setup

1. Create a Resend account and create an API key.
2. In Resend, open **Emails → Receiving** and copy your team's Resend inbound address (it ends in `.resend.app`). This is the address replies will be sent to.
3. In Resend, create a webhook for the **email.received** event. Set its endpoint to:
   `https://nvgnvpekbuecsrnqtnjm.supabase.co/functions/v1/receive-darts-result-email`
4. Copy the webhook signing secret (`whsec_...`).
5. In **Supabase → Edge Functions → Secrets**, add:
   - `RESEND_API_KEY`: your Resend API key
   - `RESEND_WEBHOOK_SECRET`: the Resend webhook signing secret
   - `ADMIN_EMAIL`: the email address that should receive and reply to result requests
   - `RESULT_EMAIL_FROM`: for initial testing, `Perez Darts <onboarding@resend.dev>`. Resend's test sender is restricted to your verified Resend account email. To send to another address, verify a sending domain and use an address on that domain.
   - `RESULT_EMAIL_REPLY_TO`: the inbound address copied in step 2
6. The Supabase workflow deploys both Edge Functions automatically when their files change. It also deploys the functions on the next push to `main`.
7. The five-minute email worker calls the sender function automatically. To test immediately, run **Actions → Send pending darts result emails → Run workflow**.
8. When the result email arrives, reply with `WIN` or `LOSE` as the first line. The webhook applies the result to the pending virtual bets.

The existing GitHub Actions secrets `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` are still used by the hourly worker. Do not add your Resend API key or webhook secret to browser code, and never paste any secret into chat or commit it to GitHub.
