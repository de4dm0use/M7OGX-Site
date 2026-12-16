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
