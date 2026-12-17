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
The hourly GitHub Actions worker checks pending virtual bets against the Live2Sport results feed. If a match is still unresolved, it emails the administrator a question such as **“Did Player A beat Player B?”**.

Reply to that email with just:
- `WIN` — the first named player beat the second.
- `LOSE` — the second named player beat the first.

A separate lightweight worker checks the inbox every 15 minutes and settles the pending virtual bets using the reply. Each match request has a one-use code in the email subject, so unrelated emails cannot settle a match. Automatic feed settlement still runs first.

### Free Gmail result emails

Email requests and WIN/LOSE replies use Google Apps Script, so no Gmail app password, paid email API or custom domain is needed. The script is in `google-apps-script/Code.gs`.

1. Open [Google Apps Script](https://script.google.com/) while signed into the Gmail account you want to use, create a project, and paste in the contents of `google-apps-script/Code.gs`.
2. In **Project Settings → Script Properties**, add:
   - `SUPABASE_URL`: your Supabase project URL
   - `SUPABASE_SERVICE_ROLE_KEY`: the Supabase service-role key (keep it private; never put it in GitHub or chat)
   - `ADMIN_EMAIL`: the Gmail address that should receive and reply to result requests
3. Select `setup` and click **Run**. Approve the Google permissions. This creates a trigger that checks every five minutes.
4. Test by placing a virtual bet on an unresolved match. The Gmail account receives a message asking whether the first player beat the second.
5. Reply to that email with `WIN` or `LOSE` as the first line. The next check applies the result and settles the virtual bets.

The hourly GitHub Actions worker continues checking the sports feed automatically. Google Apps Script handles the email requests and replies separately. The database service-role key belongs only in Apps Script Script Properties; never share it.
