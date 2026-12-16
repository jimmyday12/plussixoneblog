# Model v2 Phase 0: notes

December 2026. Companion to `phase0-scorecard.md` (numbers) and
`scripts/model_v2/README.md` (how to run things).

## Setup

R 4.3.3 (Ubuntu 24.04 `r-base`) with CRAN binaries from Posit Package Manager:
tidyverse, fitzRoy 1.8.0 (CRAN), here, arrow, testthat, lubridate, jsonlite,
httr, cli, tibbletime, elo, fst. Steps are in
`scripts/model_v2/setup/install_r.sh`, ready to save as the cloud
environment's setup script. `qs` is archived on CRAN, so caches are parquet.

## Data we have

| Data | Coverage | File |
|---|---|---|
| Matches (goals, behinds, points, venue, date, kick-off, round, finals) | 1897-2026, 17,056 games | `data_files/model_v2/matches.parquet` |
| Venues (lat/long, state, time zone) | all 52 venues ever used | `venues.csv` |
| Team home bases (by season range) | 20 clubs | `team_bases.csv` |
| Travel km, time zones crossed, km since last game, days' rest, interstate | every team-game | `team_games.parquet` |
| Player stats, AFL.com.au (incl. AFL Player Ratings) | 2012-2026, every game | `raw/player_stats_afl_<yr>.parquet` |
| Lineups, AFL.com.au (final 22 + sub; emergencies from 2024) | 2012-2026 | `raw/lineups_afl_<yr>.parquet` |
| Squiggle tips, every model | 2017-2026 | `raw/squiggle_tips_<yr>.parquet` |
| Squiggle games (round names, finals flags, kick-off times) | 2000-2026 | `raw/squiggle_games_<yr>.parquet` |

`data_files/raw-data/stats.rds` turned out to be the same AFL.com.au player
stats for 2015-2023 only, so the new cache supersedes it (it's kept as a
fallback in the loader).

## What's missing

- **fryzigg** (`fetch_player_stats_fryzigg`): fitzRoy downloads it from
  `http://www.fryziggafl.net`, plain HTTP. The cloud proxy only tunnels
  HTTPS, and the site's HTTPS endpoints fail (`www.` presents a certificate
  for another name; the bare domain resets). The loader is written and will
  work from a machine that can reach it, but nothing needs it yet: AFL.com.au
  has rating points, and SuperCoach is the only notable extra.
- **Announced (pre-game) lineups for past rounds.** The AFL API returns the
  final team for completed games, not the Thursday selection with late
  changes. For backtesting the lineup layer that's fine: it's an upper
  bound. The "expected lineup" fallback level can be simulated as last
  week's 22.
- **Pre-2012 player data** (AFL Tables has basic stats back to 1965; not
  pulled, as nothing in Phase 1-2 needs it).

Hosts added to this environment's allowlist this session: aflapi.afl.com.au,
api.afl.com.au, afltables.com, www.footywire.com, www.fryziggafl.net,
fryziggafl.net.

## Data fixes compared with AFLM.rds and states.rds

- The two 2026 Wildcard Finals have `Round.Number = NA` and
  `Round.Type = "Regular"` in AFLM.rds. In v1 they were updated with full K
  instead of the finals multiplier. The match table takes rounds and finals
  flags from Squiggle for 2000+ (Wildcard = round 25, GF = round 29 in 2026).
- Three Grand Finals (2002, 2006, 2015) are home/away swapped relative to
  Squiggle and AFL.com.au. Left as is (v1 history depends on it), flagged in
  `squiggle_swapped`; joins try both orders.
- states.rds has the Gabba's ground as "Moorabbin Oval" and lacks Norwood
  Oval, Barossa Park, Hands Oval and Summit Sports Park. Fixed in the venue
  table.

## Reproducing v1's 2026 Squiggle record

Squiggle has PlusSixOne at **46.91 bits, 24.92 MAE, 152 tips over 216
games**. Three runs of the live v1 code (unchanged; sourced read-only):

| Run | Bits | MAE | Tips | Probabilities identical to Squiggle |
|---|---|---|---|---|
| Walk-forward by round | 46.08 | 25.17 | 155 | 173 / 216 |
| Walk-forward by day | 46.33 | 25.09 | 155 | 175 / 216 |
| Replay of published runs | **46.72** | **25.01** | **152** | **204 / 216** |

The replay rebuilds each published run from
`AFLM_predictions_history_2026.csv`: which results it knew, and the venue
names its fixture used. It matches the run log on 206 of 209 games, so the
harness and wrapper reproduce v1's arithmetic exactly. The clean
walk-forward differs from what was published for these reasons:

1. **Sponsor venue names at prediction time** (38 games, worth +1.3 bits to
   the published numbers). The AFL.com.au fixture says "ENGIE Stadium",
   "People First Stadium", "Corroboree Group Oval Manuka", "Ninja Stadium",
   "University of Tasmania Stadium", "TIO Traeger Park", and so on.
   `venue_fix()` doesn't map these, so until a game is played its venue
   doesn't match the AFL Tables name in the results and the home team's
   venue experience is understated. That shrank GWS's and Gold Coast's home
   advantage, which happened to help in 2026.
2. **Rounds 17-19 tipped from round-16 ratings** (18 games, −0.6 bits). The
   run log has no runs between 29 June and 23 July; Squiggle's tips for those
   rounds equal the 29 June run.
3. **Opening Round preseason quirk** (5 games, −0.8 bits). v1 only applies the
   off-season carry-over when it processes the first completed game of a
   season. The first Opening Round game was tipped from unregressed 2025
   ratings; the other four, tipped after it, were regressed.
   `v1_elo_model(regress_preseason = TRUE)` fixes this: +6.8 bits over
   2012-2026.
4. **Within-round updates.** The workflow reruns Thursday to Monday, so later
   games in a round see earlier results ("by day" ≈ live; "by round" doesn't).

The remaining 0.19 bits / 0.09 MAE come from 12 games. Nine were tipped by
runs the log doesn't keep (it stores only the last run per round, so most of
these are Thursday-night games). Three are replay mismatches: two Gather
Round games at Barossa Park, where the venue history at the time can't be
rebuilt, and one St Kilda v Hawthorn game. Squiggle's numbers for those
games can't be rebuilt from what's in the repo.

**Baseline to beat in Phase 1:** the clean walk-forward by round, v1 with the
preseason fix: 473.4 bits, 28.09 MAE over 2012-2026 (3,097 games), 191.5 bits,
26.64 MAE over 2021-2026.

## Suggested first Phase 1 experiment

**Margin-based attack/defence ratings on scoring shots, run through the
harness against the v1 baseline.**

- Each team gets an attack and a defence rating in scoring shots. Expected
  shots = league mean + attack(team) − defence(opponent) + venue term.
  Update both ratings after each game on (actual − expected) shots, with a
  K tuned on walk-forward log loss.
- Points = shots × conversion, with conversion shrunk hard to the league
  mean. Predicted margin = expected points difference. Probability comes
  from a normal on the margin, with SD fitted walk-forward (~36 points,
  `rmse_margin` above).
- Venue term: start simple. Use the 2026 finding: replace v1's
  venue-experience log ratio with a home-ground term plus `travel_km` and
  `tz_crossed` from `team_games.parquet`.
- Return `pred_home_score`/`pred_away_score` and samples, so the scorecard's
  score RMSE and coverage columns fill in from day one.

It's cheap (one pass over the games, like Elo), uses only data we have, is
exactly Layer A of the plan, and tells us early how much of the ~8-bit gap
to the leaders comes from using margins at all.
