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
- Responsive dashboard with fixed mobile quick navigation\n- Community activity feed that combines repeat picks and totals virtual points\n- All-time, weekly and monthly community rankings\n- Personal prediction history, accuracy and achievements\n- UK-time daily challenges with database-verified progress and claim-once XP points\n- Tournament winner predictions, editable until kickoff, with 3 points for a confirmed correct pick\n- Tournament standings based on confirmed results; tournament points never affect the virtual balance\n- Private online 301/501 multiplayer rooms with real-time score synchronisation\n- Local two-player and computer-practice darts modes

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

## Automatic result checks and admin email buttons

The hourly GitHub Actions worker checks pending virtual bets against the Live2Sport results feed. When a match still needs an administrator decision, a separate five-minute worker asks Supabase to send an email through Resend.

Each email contains **WIN** and **LOSE** buttons. Clicking a choice opens a confirmation page; the administrator must press **Confirm result** before any virtual bets are settled. This extra confirmation prevents email security scanners from accidentally settling a match. Links are random, single-use, and expire after seven days.

### Resend setup

1. Create a Resend account and an API key with permission to send emails.
2. Verify the email address you will send notifications to, if Resend's test sender requires it.
3. In **Supabase → Edge Functions → Secrets**, add:
   - `RESEND_API_KEY`: your Resend API key
   - `ADMIN_EMAIL`: the address that should receive result notifications
   - `RESULT_EMAIL_FROM`: for initial testing, `Perez Darts <onboarding@resend.dev>`. Resend's test sender is restricted to your verified Resend account email. To send to other recipients, verify a sending domain and use an address on that domain.
4. The existing GitHub Actions workflow deploys the database migration and the `send-darts-result-email` and `result-decision` Edge Functions when changes are pushed to `main`.
5. The five-minute email worker runs automatically. To test immediately, use **Actions → Send pending darts result emails → Run workflow** when at least one match has pending virtual bets.

**No inbound email, custom domain for receiving, reply-to address, or Resend webhook is needed.** The old inbound-reply function is no longer part of the workflow.

The existing GitHub Actions secrets `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` are still used by the hourly worker. Do not add your Resend API key or webhook secret to browser code, and never paste any secret into chat or commit it to GitHub.
