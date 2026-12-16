# Model v2 (in development)

Plan: `docs/model-v2/research-and-plan.md`. Nothing here is sourced by the
live pipeline (`scripts/weekly_data_process/`, `data_process.yaml`,
`weekly-monash-tips.yaml`). Data goes to `data_files/model_v2/`.

## Setup

`setup/install_r.sh` records how R and the packages were installed in the
cloud container (Ubuntu 24.04, R 4.3.3, CRAN binaries from Posit Package
Manager). It's idempotent, so it can be saved as the environment's setup
script. Caching uses parquet (arrow); `qs` is archived on CRAN.

## Data (`data/`), run from the repo root

| Script | Output | Notes |
|---|---|---|
| `squiggle.R` | `raw/squiggle_{tips,games}_<yr>.parquet`, `raw/squiggle_sources.parquet` | Benchmarks only. Generic User-Agent. |
| `venues.R` | `venues.csv`, `team_bases.csv` | Lat/long, state, IANA time zone for all 52 venues in AFLM.rds. |
| `matches.R` | `matches.parquet`, `team_games.parquet` | Needs the Squiggle games cache for 2000+ rounds and kick-off times. |
| `player_stats.R [from to]` | `raw/player_stats_afl_<yr>.parquet`, `raw/lineups_afl_<yr>.parquet` | AFL.com.au via fitzRoy, 2012+. fryzigg is plain HTTP and not reachable from the cloud environment. |

`matches.parquet` key columns: `game_id` (= AFLM.rds `Game`),
`squiggle_game_id`, `season`, `round_number` (Squiggle numbering: Opening
Round 0, Wildcard 25 in 2026), `round_index` / `round_key` (ordering),
`is_final`, `is_grand_final`, `date`, `start_utc`, `venue`, teams,
goals/behinds/points, `margin`, `result` (1/0/0.5). `*_v1` columns are what
the live v1 model uses (venue experience, its round numbers and finals flag).

`team_games.parquet`: one row per team per game with `travel_km` (home base
to venue), `tz_crossed`, `km_since_prev`, `days_rest`, `interstate`.

## Evaluation (`eval/`)

- `harness.R`: model interface (`new_model(name, predict)`), `walk_forward()`
  by round, by day or on a custom timetable, `scorecard()`,
  `squiggle_reference()`, `compare_with_squiggle()`.
- `metrics.R`: Squiggle bits, tips, MAE, log loss, Brier, calibration, PIT
  and interval coverage for score samples.
- `models/v1_elo.R`: the live Elo wrapped in the interface.
- `reproduce_v1.R`: the 2026 reproduction check against Squiggle.
- `run_backtest.R [round|day]`: 2012-2026 backtest and
  `docs/model-v2/phase0-scorecard.md`.

A model's `predict(history, fixtures, context)` gets every completed game
before the cut-off (back to 1897), the fixtures with results removed, and
`context$upcoming` (rest of the season's fixture). It returns `game_id`,
`prob_home`, `pred_margin`, and optionally `pred_home_score`,
`pred_away_score` and `score_samples` (list of n x 2 matrices).

## Tests

`Rscript tests/model_v2/run_tests.R`
