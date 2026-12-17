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

## Phase 1: shots-ratings model (`eval/models/shots_ratings.R`)

Scoring-shot attack/defence ratings (MoSSBODS-style), negative binomial
shots joined by a Gaussian copula, binomial goals. Write-up:
`docs/model-v2/phase1-shots-model.md`; generated tables:
`docs/model-v2/phase1-shots-results.md`.

- `shots_ratings_model(params)`: harness model. The pass is cached on the
  history, so a 2012-2026 backtest with 4,000 samples a game takes under a
  minute. `tuned_params("combined")` (from `tune_shots.R`) is the
  recommended configuration; `SR_PARAMS` documents every switch.
- `sr_prepare()` + `sr_fast_backtest()` / `sr_fast_loss()`: the same
  walk-forward with an analytic normal probability (for tuning).
- `tune_shots.R <config>`: L-BFGS-B on 2000-2016 walk-forward log loss,
  writes `data_files/model_v2/tuning/shots_<config>.json`.
- `models/residual_ml.R`: tidymodels residual layer (xgboost / glmnet) on
  the backbone's residual, refitted each season, trained only on the
  backbone's pre-game state for past games.
- `run_shots_backtest.R [runs] [report]`: harness runs to
  `data_files/model_v2/backtests/shots_<run>.parquet` (+ `_dist` with PIT
  and coverage), bootstrap vs v1, and the results file.

## Phase 1b: venue values, totals, distribution width

Write-up: `docs/model-v2/phase1b-venue-values.md`; generated tables:
`docs/model-v2/phase1b-results.md`. Everything is a switch in
`shots_ratings.R` that is off by default, so Phase 1 reproduces exactly
(a test checks the stored combined backtest).

- Venue Performance Values: `vpv = "venue" | "state" | "venue_state" |
  "home_away"` (`"team"` is a diagnostic), with `vpv_w`, `vpv_n0` (shrinkage) and
  `vpv_decay` (per season). Learned in the same pass from the base
  shot-margin residual; 0 for a team with no games at a venue.
- Totals: `mu_reset` (start-of-season move of `mu` toward last season's
  mean), tuned with `mu_alpha` and `conv_alpha` on walk-forward score RMSE
  (`sr_fast_rmse()`, objective `score_rmse` in `tune_shots.R`).
- Distribution: `tail_mix = "gamma" | "invgamma" | "t_copula"`,
  `tail_shape`. `sr_fast_logdens()` (objective `score_logdens`) scores the
  whole (home, away) distribution, which log loss mostly can't see.
- `tune_shots.R`: configs can build on another config (`base`) and use any
  of the objectives `log_loss`, `score_rmse`, `score_logdens`,
  `margin_mae`. The final chain is `p1b_totals -> p1b_final -> p1b_sims`.
- Margin stretch: `stretch` scales the predicted margin at prediction
  time and keeps the total (default 1). `p1b_coherent` tunes it in
  alternation with `var_scale` (`tune_alternating()`); flagged post hoc and
  not adopted, see the write-up.
- `run_shots_backtest.R`: runs in `RUNS_1B`, `ml_tune_1b`, `xgboost_1b`,
  `glmnet_1b` (on `p1b_final`), `ml_tune_1bc`, `xgboost_1bc`, `glmnet_1bc`
  (on `p1b_coherent`), and `report_1b` (`report_phase1b.R`). Backtests also store
  CRPS, kernel log scores, total-score coverage and PIT.

## Tests

`Rscript tests/model_v2/run_tests.R`

## Phase 1c: Layer A backbone (form, home advantage, rest, totals, width)

Write-up: `docs/model-v2/phase1c-layer-a.md`; generated tables:
`docs/model-v2/phase1c-results.md`. Every switch is off by default, so
Phase 1 combined and `p1b_final` reproduce exactly (`tests/model_v2/test-phase1c.R`).

- Two-timescale ratings: `fast = "attdef" | "margin"` adds a fast "form"
  component next to the slow ratings, with `fast_k` (learning rate),
  `fast_decay` (retention each game) and `fast_carry` (season carry).
- Time-varying home advantage: `hga_alpha` (per game) with `hga_reset`
  (season reset toward last season's observed home edge), or a learned
  multiplier on the whole venue term (`hga_scale_alpha`, `hga_scale_reset`).
- Rest / fatigue: `sr_schedule_features()` builds per team-game breaks in days
  and hours (kick-off times are in `matches.parquet`), team byes, short breaks
  in the last three games and short-break-after-interstate flags, from the
  fixture only. Model terms `b_short` (break < `short_hours`), `b_bye`,
  `b_cum`, `b_short_travel`. `eval/rest_analysis.R` is the 2000-2016
  descriptive analysis the variants were specified from.
- Totals: `mu_season = "month"` with `mu_m3`..`mu_m9` (June = 0): a month
  profile on top of the deseasonalised league mean.
- Width: `width_wf = L` re-fits `var_scale` at each season start on the
  trailing L seasons' score log density (`sr_width_fit()`).
- `tune_shots.R`: `PHASE1C_CONFIGS` and the selection rules `choose_form()`,
  `choose_hga()`, `choose_rest()`, `choose_totals()`, `choose_width()`;
  the final chain is `p1c_loc -> p1c_totals -> p1c_final -> p1c_sims`.
- `run_shots_backtest.R`: runs in `RUNS_1C`, `width_choice`, and `report_1c`
  (`report_phase1c.R`).

## Phase 2: Layer B (lineups)

Write-up: `docs/model-v2/phase2-layer-b.md`; generated tables:
`docs/model-v2/phase2-results.md`. Every switch is off by default, so
`p1b_final` and `p1c_final` reproduce exactly (`tests/model_v2/test-phase2.R`).

- `models/lineups.R`: player values (recency-weighted AFL Player Rating
  points per full game, shrunk toward a replacement rate) and, per team and
  game, the lineup delta L = value(named team) - value(typical 22 of the last
  N games), plus the expected level (last game's 22) and the B2 features.
  All walk-forward at each round's cut-off. `load_lineup_features()` caches
  `data_files/model_v2/lineup_features.parquet`; `add_lineups(travel)` joins
  the columns onto the travel table the model already takes;
  `lineup_features_safe()` is the production entry point (never errors).
- `eval/lineup_analysis.R`: the 2012-2016 player-level analysis that sets the
  value parameters (`tuning/lineup_values.json`).
- `shots_ratings.R`: `lineup = "none" | "named" | "expected"`, `beta_lu`,
  `beta_lu_exp`, `lu_n`. B1 adds `beta_lu x (L_home - L_away)` shots to the
  venue term at prediction time only; each game degrades named -> expected ->
  none and records `lineup_source`.
- `models/lineup_ml.R`: B2, a tidymodels residual layer with lineup features.
- `tune_shots.R`: `PHASE2_CONFIGS` (tuned on 2013-2016) and the bootstrap
  selection rules `choose_lu_n()`, `choose_form_2()`, `choose_b1()`.
- `run_shots_backtest.R`: `p2_rules` (saves `tuning/shots_p2_rules.json`),
  `RUNS_2`, `p2_b2_tune`, `p2_b2`, the flagged diagnostic `p2_wfbeta`, and
  `report_2` (`report_phase2.R`).
- `eval/shadow_2027.R`: the v2 production config (`v2_production_params()`,
  `tuning/v2_production.json`), the pre-registered 2027 shadow configs
  (`SHADOW_2027`) and decision rules (`shadow_midseason()`,
  `shadow_end_of_season()`); see `docs/model-v2/phase2-preregistration-2027.md`.

## Phase 3: season sims, output contract, the v2 weekly run

Write-up: `docs/model-v2/phase3-sims-and-outputs.md`; generated tables:
`docs/model-v2/phase3-sims-results.md`.

- `sims/season_sims.R`: `v2_engine()` (the production pass, advanced
  incrementally), `simulate_season()` (strengths drawn once per sim from the
  model's rating uncertainty, every remaining game's goals and behinds from the
  production score simulator `sim_scores()`, ladder by premiership points then
  percentage, finals with the wildcard round from 2026 and the top-8 system
  before), `sims_at_cutoff()`. `v2_prod_params()` reads
  `tuning/v2_production.json`.
- `sims/validate_sims.R [fit] [validate] [replay] [report]`: the strength
  uncertainty fit (2000-2016, `tuning/sims_strength.json`), calibration of
  top-8 / top-4 / minor premiership / premiership over 2017-2026 cut-offs,
  the 2026 sims replay, and `phase3-sims-results.md`. Outputs in
  `data_files/model_v2/sims/`.
- `sims/outputs.R`: the v1 output contract (same files and columns; extras
  `Home.Score.Pred`, `Away.Score.Pred`, `Margin.SD`, `Lineup.Source`, real
  `Perc`), the rating history behind the "ELO" columns (1500 + rating in
  points of margin), and `monash_table_v2()` (gauss SD = `Margin.SD`).
- `data/lineup_feed.R`: Layer B production feed (`fetch_player_stats_afl`,
  `fetch_lineup_afl`, `lineup_features_safe()`), the Round 1 list check
  (`exp_roster` in `lineups.R`, off by default) and the SUB / INT / EMERG
  checks. Never fails: any error gives Layer A.
- `run_weekly_v2.R [live | replay <season> [round]]`: the weekly run into
  `data_files/model_v2/processed-data/`, with the shadow log
  (`data_files/model_v2/shadow/weekly_<season>.csv`, every `SHADOW_2027`
  config) and the run log (`data_files/model_v2/logs/weekly_runs.csv`).
  Env: `V2_SIMS`, `V2_SHADOW=0`, `V2_LINEUPS`, `V2_OUT_DIR`.
- `sims/check_replay.R`: the 2026 replay against the `p2_prod` / `p2_a` backtests.
- Lineup carry (on in the weekly run, `V2_LINEUP_CARRY=0` turns it off): once
  teams are named, each named team's lineup term is carried into its next 8
  games in the sims with a linear fade (`lineup_carry_terms()`,
  `simulate_season(carry = )`). Evaluated in `eval/lineup_carry_eval.R`,
  `docs/model-v2/lineup-carry-results.md` (season-start sims log loss 0.4060 ->
  0.4006 over 2017-2026).
- Tests: `tests/model_v2/test-phase3.R` and `tests/model_v2/test-contract.R`
  (runs against `data_files/model_v2/processed-data/` or `V2_CONTRACT_DIR`).
- `refresh_v2_data.R [season]`: append-only refresh of the season's caches
  (matches, team games, player stats, lineups, lineup features) for the 2027
  shadow scoring. `.github/workflows/model_v2.yaml` runs it after each v2
  weekly run (shadow only; writes `data_files/model_v2/` only).

## List adjustment (pre-season lists; not adopted)

Write-up: `docs/model-v2/list-adjustment.md`; generated tables:
`docs/model-v2/list-adjustment-results.md`. Every switch is off by default, so
production (`p2_prod`) reproduces exactly (`tests/model_v2/test-list-adjust.R`).
By the pre-registered rules the term failed held out (−5.2 bits, +0.14 MAE
against `p2_prod`, worse season-start sims), so it is in neither production
nor the 2027 shadow.

- `data/player_lists.R [from to]`: AFL club lists (`fetch_player_details_afl`),
  `raw/player_lists_<season>.parquet`, 2012-2027; `list_for_season()` drops
  mid-season draftees.
- `eval/models/list_adjust.R`: per club and season, the best 22 of the new list
  (top 22 by rate x expected share, Phase 2 player values at the end of the
  previous season) against the typical 22 of its last 8 games (`dlist`,
  `list_adj = "best22"`) or against the best 22 of last season's list
  (`dchange`, `list_adj = "change"`), centred by season. Cached in
  `list_deltas.parquet`.
- `shots_ratings.R`: `list_adj`, `beta_list`. At the season rollover, after the
  carry, each team's attack and defence move by `beta_list x ΔList / 2`
  (`sr_list_shift()`, in the pass and in `sr_regress()`), so the season sims
  see it in every game.
- `eval/list_adjust_eval.R [tune] [rules] [runs] [sims] [y2027] [decide] [diag] [report]`:
  `beta_list` tuned on 2013-2016 (`tuning/shots_ls_*.json`), rules LD / LT
  (`tuning/list_rules.json`), harness runs `ls_prod`, `ls_a`, `ls_alt`,
  season-sim validation with and without the term (`list_adjust/`), the 2027
  per-team table, and the flagged post-hoc β sweep (`diag`).
- `tune_shots.R`: a config can start from `base_params` (a function), e.g. the
  fixed production config. `validate_sims()` takes `params`.
