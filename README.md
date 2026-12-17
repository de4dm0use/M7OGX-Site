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

## Optional two-way SMS result settlement
The hourly settlement worker can send one SMS for each match that still has pending virtual bets after the automatic feed check. Reply to the SMS with:
- `WIN CODE Player Name` — mark that player as the winner.
- `LOSE CODE Player Name` — mark that player as the loser (the other selected player is treated as the winner).
- `HELP` — receive the reply format again.

Each request has a one-use code that expires after seven days. Only the configured administrator phone number can reply, and the Supabase webhook verifies Twilio's request signature. Result replies settle virtual bets only.

Configure these GitHub Actions repository secrets:
- `SUPABASE_URL`: this project's Supabase URL
- `SUPABASE_SERVICE_ROLE_KEY`: Supabase service-role key (server-side only)
- `TWILIO_ACCOUNT_SID`
- `TWILIO_AUTH_TOKEN`
- `TWILIO_FROM_NUMBER`: Twilio number enabled for SMS, in E.164 format
- `ADMIN_PHONE_NUMBER`: administrator's receiving phone number, in E.164 format

The existing `SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD` and `SUPABASE_PROJECT_ID` secrets are also required for migrations and Edge Function deployment. After adding the SMS secrets, run **Actions → Deploy Supabase migrations → Run workflow** so the webhook secrets are copied securely to Supabase.

In Twilio Console, set the phone number's **A message comes in** webhook to:
`https://nvgnvpekbuecsrnqtnjm.supabase.co/functions/v1/sms-result-webhook`
using **HTTP POST**.

Never commit or paste service-role keys or Twilio credentials into browser code or chat. SMS is optional; without the Twilio secrets the normal automatic settlement continues and SMS alerts are skipped.
