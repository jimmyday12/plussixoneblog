# Phase 3: season simulation, output contract and the v2 weekly run

Phase 3 builds the season simulation on the fixed v2 production model, a
weekly entry script that writes v1-shaped outputs, and the Layer B production
feed. It also covers the Phase 4 prep: a round-by-round replay of 2026
through that script. Generated tables are in `phase3-sims-results.md`.

The production model is not changed here. `v2_prod_params()` reads
`tuning/v2_production.json`, and a test checks it equals
`v2_production_params()` in `eval/shadow_2027.R`. The 2027 shadow configs and
decision rules are untouched. Nothing under `scripts/weekly_data_process/`,
`.github/workflows/`, `data_files/processed-data/` or `data_files/raw-data/`
was modified.

**Headline.**

- **Sims are calibrated on held-out seasons.** Over 2017-2026 (cut-offs at season start and after rounds 6, 12 and 18; 720 team-cut-offs per event), pooled log loss and Brier with strength uncertainty against without it:

  | event | log loss | Brier | log loss, no uncertainty |
  |---|---|---|---|
  | top 8 | 0.421 | 0.141 | 0.453 |
  | top 4 | 0.306 | 0.099 | 0.315 |
  | minor premiership | 0.126 | 0.035 | 0.132 |
  | premiership | 0.178 | 0.049 | 0.187 |

  Calibration bins track the observed rates. For example, top-8 calls at 0.70 come in at 0.68, and calls at 0.87 at 0.83.
- **The contract holds.** Every v1 file is written to `data_files/model_v2/processed-data/` with v1's columns in v1's order, and the only extras are the agreed ones. The contract tests pass against the folder.
- **The 2026 replay matches the backtest exactly.** All 30 rounds, finals included, ran through `run_weekly_v2.R`. Each game's prediction from the run at its round's cut-off equals the `p2_prod` backtest (probability and margin, difference 0). The Layer A and production shadow logs match `p2_a` and `p2_prod` for all 218 games.
- **The site renders.** The two data pages of the site render against the v2 folder in both states: end of the 2026 replay, and the 2027 pre-season live run.

## 1. Season simulation (`scripts/model_v2/sims/season_sims.R`)

### 1.1 One simulation

1. **Strengths are drawn once per simulation.**
   - Each team gets a shot-margin error δ ~ N(0, sd²), constant for the rest of the season.
   - Half of δ is added to the team's attack rating and half to its defence rating, so expected totals don't move.
   - sd is the model's own rating uncertainty (§1.2).
2. **Every remaining game is simulated with the production score simulator.**
   - The simulator is the model's own: negative binomial scoring shots joined by the Gaussian copula, then binomial goals.
   - The means come from `sr_predict_moments()` at the cut-off state, plus the perturbation.
   - `sim_scores()` reproduces `sr_simulate_one()` draw for draw when the means are constant (tested).
   - So each simulation has real points for and against, and real percentage.
3. **Ladder.** Premiership points (4 a win, 2 a draw), then percentage (100 × PF / PA), then a random draw.
4. **Finals use the same simulator and the same perturbed strengths.**
   - **2026 on:** top 10. Wildcard round 7 v 10 and 8 v 9. Then QF 1 v 4 and 2 v 3; EF 5 v (7/10 winner) and 6 v (8/9 winner); SF, PF, GF.
   - **Before 2026:** the top-8 system.
   - The higher-ranked team is the home team at its home base. The Grand Final is at the M.C.G. A drawn final is a coin flip.
   - **Completed finals are taken as played:** a bracket game whose two teams met in a completed final that season uses the real result.
5. **Lineups.**
   - Only the next round can carry a lineup term. The weekly run passes its moments in (named, then expected, then none).
   - Every later round is level (iii), Layer A.
   - The validation runs use Layer A throughout.

**Note on the EF pairing.** The live v1 code (`5-finals_sims.R`) pairs EF1 as 5th v the 8/9 winner. The 2026 finals were played the other way: Geelong (5th) met Carlton, the 7 v 10 winner, and Adelaide (6th) met Footscray. v2 follows the bracket as played. With the v1 pairing, the 2026 replay's GF-week sims could not find the completed finals in the bracket and re-simulated them. This is worth fixing in v1 too. It was not changed here, because it is the live pipeline.

10,000 sims of a whole season take about 5 seconds. Finals moments are
computed once per ordered pair of teams (306 pairs × 2 venues).

### 1.2 Strength uncertainty (fitted on 2000-2016 only)

`sims_strength_fit()` (in `validate_sims.R`) works on every H&A round cut-off of 2000-2016:

1. Predict each remaining H&A game from the cut-off state (Layer A, no updating). This is exactly what the sims do.
2. Take each team's mean shot-margin residual over its remaining games.
3. The variance of those team means across teams, minus the game-to-game noise (within-team s² / n), estimates the variance of a strength error that stays constant over the rest of the season.

A weighted fit over 352 cut-offs gives:

**sd² = 10.67 − 0.035 × (games left)**, in shots of margin.

- That is about 3.2 shots, or roughly 12 points of margin per team.
- It is almost flat in games left.
- By bucket, the estimates are U-shaped: 13.5 with ≤ 5 games left, 8-10 in mid-season, 13.4 with 20+ left. They are noisy at both ends, so the linear fit is close to a constant. Stored in `tuning/sims_strength.json`.

v1 perturbs its ratings by the spread of the ratings themselves. v2 uses
the model's measured error instead.

### 1.3 Validation (2017-2026, held out)

`validate_sims.R validate` ran 4,000 sims at four cut-offs in each of 2017-2026: season start, and after H&A rounds 6, 12 and 18. Every probability was scored against the final ladder and the premier. Full tables are in `phase3-sims-results.md`.

| event | log loss | log loss, no uncertainty | Brier | climatology Brier |
|---|---|---|---|---|
| top 8 | **0.421** | 0.453 | 0.141 | 0.247 |
| top 4 | **0.306** | 0.315 | 0.099 | 0.173 |
| minor premier | **0.126** | 0.132 | 0.035 | 0.052 |
| premier | **0.178** | 0.187 | 0.049 | 0.052 |

- **Strength uncertainty helps.** It lowers pooled log loss for every event. The biggest gains are at season start: top 8 goes from 0.618 to 0.577 and premiership from 0.221 to 0.200.
- **Calibration** (all cut-offs pooled):

  | top 8 | predicted | observed |
  |---|---|---|
  | 0.05-0.2 bin | 0.12 | 0.14 |
  | 0.4-0.6 bin | 0.49 | 0.49 |
  | 0.8-0.95 bin | 0.87 | 0.83 |

  Top-4 bins agree within ±0.07. The small premiership top bin (3 calls at 0.42) missed all three.
- **Ladder positions.** Mean absolute error of projected wins against final wins is 2.7 at season start, 2.0 after round 6, 1.5 after round 12 and 0.9 after round 18. Percentage is within 14, 10, 6 and 4 points.
- **Premiership probabilities** are only slightly better than climatology at season start (Brier 0.050 against 0.053). That is expected for an 18-team knockout.

### 1.4 2026 replay of the sims

Sims from the start of every third round of 2026 against the final ladder:

| rounds done | wins MAE | rank MAE | top-10 Brier | P(premier = Brisbane) |
|---|---|---|---|---|
| 0 | 2.66 | 2.71 | 0.136 | 0.24 |
| 6 | 2.31 | 2.26 | 0.152 | 0.19 |
| 12 | 1.77 | 1.55 | 0.127 | 0.07 |
| 18 | 0.96 | 0.63 | 0.052 | 0.12 |
| 24 | 0.42 | 0.52 | 0.000 | 0.10 |

- The big misses at season start were the top two. Fremantle (1st) was projected 9.0th and Sydney (2nd) 9.3rd. Both rated about average after 2025.
- By round 18 the projected ranks are within 0.6 of the final ladder on average.

## 2. Output contract (`scripts/model_v2/sims/outputs.R`)

v2 writes v1's files with v1's columns, in v1's order, to
`data_files/model_v2/processed-data/`. The live pipeline's raw-data files go to the same folder.

| file | as v1 | v2 additions |
|---|---|---|
| `AFLM_results.csv` | same rows (every game since 1897) and columns | ELO columns, `Probability` and `Prediction` are v2 from 1990 (see below) |
| `AFLM_predictions.csv`, `predictions.csv` (Monash), `predictions_new.csv` | every unplayed game | `Home.Score.Pred`, `Away.Score.Pred`, `Margin.SD`, `Lineup.Source` |
| `AFLM_predictions_history_<yr>.csv` | v1's snapshot logic | same extras |
| `AFLM_elo.csv`, `current_elo.csv` | same shape | v2 rating |
| `AFLM_sims_combined.csv`, `AFLM_sims_history.csv` | same columns, wildcard-era meanings | `Perc` is real |
| `AFLM_home_away_ongoing.csv`, `AFLM.rds`, `AFLM_sims.rds`, `AFLM_sims_summary.csv`, `AFLM_sims_positions.csv` | same structure | |

- **Probability, Prediction.**
  - `Probability` is the model's P(home win) from 4,000 simulated scores, with draws counting half.
  - `Prediction` is the median simulated margin. It minimises MAE, which is what Squiggle scores.
  - Both are the harness's numbers exactly.
- **Margin.SD** is the SD of the simulated margin for that game (33-38 points for 2027 Round 1). This is what the Monash gauss submission should use instead of the flat 40. `monash_table_v2()` builds the table the Monash script submits (Home, Away, Margin, Std. Dev., Probability) from the v2 `predictions.csv`. It submits nothing.
- **Lineup.Source** is `named`, `expected` or `none` per game.
- **"ELO".**
  - Computed as 1500 + (attack + defence) × (1 + 5 × league conversion). That is the team's margin in points against an average team at a neutral venue.
  - `ELO_pre` is the rating before a game, after the season carry for a team's first game of a season. `ELO` is the rating after the game.
  - **v2's ratings start in 1990**, its `start_season`. Rows before 1990 keep v1's values from the input, so the history files keep every game.
  - **The v2 spread is narrower.** The 2027 pre-season SD across the 18 teams is 16 points, against v1's 24 Elo points, and the range is 1470-1522. Each point is a point of margin. If the site's colour scales assume v1's spread, a fixed multiplier could be added. That would be a presentation change only.
- **Results' `Probability` / `Prediction`** for past games are v2's pre-game Layer A values: the analytic normal probability and mean margin from the state before each game. This mirrors v1's per-game numbers. The pre-round prediction that was published is in the predictions history.
- **Sims columns.**
  - `Top.10` is "made the finals" (the wildcard round).
  - `make_qf_ef` means reached week 2; `make_semis`, `make_prelim`, `make_gf` and `win_league` as in v1.
  - The ladder sums are 10 / 8 / 6 / 4 / 2 / 1.
  - `Form` is the current-season W-L(-D), and "0-0" before Round 1.
  - Once the H&A season is over, the same code gives the actual ladder (0/1 columns) and simulates only the remaining finals, with completed finals fixed.
- **v1 quirks kept on purpose:**
  - `Round` in `AFLM_sims_combined.csv` is the last completed round of the latest season in the results. It is 28 in the pre-season, and the site reads 0 or 28 as "new season".
  - The predictions-history snapshot keys on v1's round numbering.
- **One v1 data quirk handled.** The 2026 Wildcard games have `Round` NA in the live `AFLM.rds`.
  - Used as the snapshot key, NA dropped every earlier snapshot of the predictions history. v1 likely hit the same thing: its 2026 file has no snapshot 25.
  - v2 treats an NA round as one after the last numbered round (`v1_last_round()`).
  - So the wildcard-week snapshot is replaced by the QF-week one (both are "25"). The same thing happens to the Opening Round snapshot (both "0").

**Contract tests** (`tests/model_v2/test-contract.R`) run against `data_files/model_v2/processed-data/`, or `V2_CONTRACT_DIR`, and are skipped if the folder is missing. They check:

- every file exists, with v1's columns in order plus only the allowed extras;
- column types match v1's;
- `AFLM.rds` and `AFLM_sims.rds` have v1's list names;
- 18 teams, with no duplicate games;
- ELO in 1200-1800;
- probabilities in [0, 1];
- Margin.SD between 20 and 60;
- the ladder sums above, finals stages nested, total margin 0, and total wins equal to the season's H&A games;
- `sim_data_all` has 18 rows per sim.

## 3. The v2 weekly run (`scripts/model_v2/run_weekly_v2.R`)

```bash
Rscript scripts/model_v2/run_weekly_v2.R                 # live: reads data_files/raw-data/AFLM.rds (read only)
Rscript scripts/model_v2/run_weekly_v2.R replay 2026     # every round of 2026 from the caches
Rscript scripts/model_v2/run_weekly_v2.R replay 2026 5   # one round
# env: V2_SIMS (10000), V2_SHADOW=0, V2_LINEUPS=none|cache|live, V2_OUT_DIR
```

1. **Inputs.**
   - **Live:** the live pipeline's `AFLM.rds`. That is the results, plus the unplayed fixture from `$predictions`.
     - Squiggle's game list for the season is refreshed for round numbers and kick-off times.
     - v1's venue experience is re-implemented (`v1_venue_exp()`) for unplayed games. It matches `AFLM.rds` for 100% of games.
     - For completed games, `v2_inputs_from_v1()` rebuilds `matches.parquet` and the travel table exactly.
     - So when v1 is switched off, the same function can take `dat$results` / `dat$fixture` from the shared `get_data()` step.
   - **Replay:** the cached `matches.parquet` cut at a round. During the H&A season the known fixture is the rest of the H&A season; in the finals it is the next finals week.
2. **Layer B feed** (`data/lineup_feed.R`; §4).
3. **Predictions** for every unplayed game with `shots_ratings_model(v2_prod_params())`. The next round carries the lineup term.
   - If prediction with lineups throws, the run re-predicts with Layer A.
   - The feed itself returns only `game_id` on any failure, which gives level (iii) for every game.
4. **Sims** (10,000), then the rating history (cached in-process for replays), then the v1-shaped files.
5. **Shadow log.** The next round's predictions from all seven pre-registered `SHADOW_2027` configs, `layer_a` and `b2_noint` included, appended to `data_files/model_v2/shadow/weekly_<season>.csv` (`_replay` for replays).
   - These are pre-game snapshots for rule M and rule E. The walk-forward shadow runs (`shadow_2027.R run`) are still how the rules are scored.
   - Each config is wrapped in its own `tryCatch`.
6. **Run log** appended to `data_files/model_v2/logs/weekly_runs.csv`. It records:
   - lineup sources;
   - whether the feed worked;
   - list replacements and lineup flags;
   - the strength sd;
   - the run time.

A live run takes about 2.5 minutes, most of it fetching. A replay round takes about 12 seconds.

## 4. Layer B production feed (`scripts/model_v2/data/lineup_feed.R`)

- **Live.**
  - Refreshes the season's player stats: `fetch_player_stats_afl`, cached as in `player_stats.R`.
  - Fetches the next round's teams with `fetch_lineup_afl`.
  - Maps the lineups to our game ids through `fetch_fixture_afl`'s match ids. Lineups for unplayed games have no stats rows to map through.
  - Then `lineup_features_safe()`.
- **Cache (replay).** Cached stats and lineups. Player rows dated on or after the cut-off are dropped, so only the next round's named teams come from the future, as in the backtest.
- **Round 1 list check** (a production data fix, not a model change).
  - Before a team's first game of a season, its expected 22 (its last game, i.e. last season's) is checked against the AFL list for the new season (`fetch_player_details_afl(season)`).
  - Players not on the list are replaced in the expected 22 only, by a replacement-level player: no history, rate r, share e_new.
  - This is the new `exp_roster` switch in `lineups.R`. It is off by default, and a test checks it changes nothing else.
  - The 2027 lists are already published (792 players). In the 2027 pre-season live run, 27 players across the 18 last-game teams were replaced.
- **Substitute / interchange.**
  - In `fetch_lineup_afl`:
    - 2021-2025 lineups have 4 `INT` and 1 `SUB` per team;
    - 2026 lineups have 5 `INT` and no `SUB`;
    - 2024 on also list `EMERG`.
  - The 2027 lineups are not out yet: `fetch_lineup_afl(2027, 1)` returns nothing.
  - `lu_normalise_positions()` maps any position containing "SUB" to `SUB` (expected share `e_sub` = 0.3) and any "EMERG" to `EMERG` (dropped). Everything else keeps its own recency-weighted TOG.
  - So a returning substitute is handled if it is flagged with a SUB-like position, and five plain interchanges are handled as in 2026.
  - `lu_lineup_check()` logs named, INT, SUB and EMERG counts per team and flags fewer than 18 named, more than 23, or more than one SUB. Check the first 2027 run's log (`lineup_flags`).
- **Never fails.** Any error gives `features = game_id` only, which is Layer A for that round, and is logged.

## 5. Phase 4 prep: 2026 replay

`run_weekly_v2.R replay 2026` ran all 30 rounds of 2026 (Opening Round to the Grand Final week) into the v2 folder. The run took about 7 minutes with 10,000 sims and the shadow log. `sims/check_replay.R` checks:

| check | result |
|---|---|
| prediction snapshot at each game's cut-off vs `p2_prod` backtest | 209 games compared; probability and margin differences 0; `Lineup.Source` identical (all `named`) |
| shadow log `b1_prod` vs `p2_prod`, `layer_a` vs `p2_a` | 218 / 218 games each, max difference 1e-16 |
| shadow configs | all 7 logged every round, 0 errors |

The 9 games missing from the snapshot comparison are the 5 Opening Round games and the 2 Wildcard games, whose snapshots were replaced as described in §2. The shadow log covers all of them.

The folder was then left at the live 2027 pre-season state:
`run_weekly_v2.R live` gives Round 1 predictions at the expected level
(list-checked), and sims for 2027. The contract tests pass against it.

**Render check.** No Quarto CLI is available in the container: installing it system-wide was declined, and the site was not changed. Instead:

- `pages/aflm-predictions.qmd` and `pages/aflm-games.qmd` from `jimmyday12/plussixone_quarto` were copied to a scratch folder;
- their `data_url` was pointed at the local v2 folder;
- they were rendered with `rmarkdown::render` (same R code, knitr, reactable).

Both pages render without errors against the end-of-replay 2026 state and the 2027 pre-season state. A full `quarto render` of the site remains for the switch go/no-go.

## 6. Tests

- `tests/model_v2/test-phase3.R`:
  - the production params against the JSON;
  - `sim_scores` against `sr_simulate_one`;
  - the ladder order;
  - the finals brackets in both formats, and completed finals overriding the sims;
  - season-sim invariants;
  - v1 venue experience;
  - `exp_roster` off by default;
  - position normalisation;
  - the feed's fallback;
  - one replayed round equal to the backtest, with every contract file written.
- `tests/model_v2/test-contract.R`: §2.
- `Rscript tests/model_v2/run_tests.R` passes.

## 7. Shadow workflow and season caches (added 17 December 2026)

- **`.github/workflows/model_v2.yaml`** (new file; nothing else under `.github/workflows/` changed).
  - It runs after every successful `update data` run (`workflow_run`), and on Tuesday at 21:17 UTC for a pre-selection (expected-lineup) snapshot before the Wednesday Monash deadline. It can also be started by hand.
  - Steps:
    1. `run_weekly_v2.R live`;
    2. `refresh_v2_data.R`;
    3. `tests/model_v2/run_tests.R`;
    4. commit `data_files/model_v2/` only.
  - It runs in its own `model-v2` concurrency group, and pulls with rebase before each push (four tries).
  - Scheduled and `workflow_run` triggers only fire from the default branch, so it does nothing until this branch is merged to `main`.
  - Thursday-evening runs of `update data` (11:00 and 14:00 UTC) come after team selection, so they give level (i), named lineups.
- **`scripts/model_v2/refresh_v2_data.R [season]`** keeps the caches the 2027 shadow scoring needs (`shadow_2027.R run 2027` / `decide 2027`):
  - the Squiggle game list;
  - `matches.parquet` and `team_games.parquet`, rebuilt from the live `AFLM.rds` and written only if every cached game is unchanged;
  - the season's player stats and lineups (backtest seasons up to 2026 are never re-fetched);
  - lineup features for the season's new games, appended. Existing rows are never recomputed.
  - Checks so far:
    - In the 2027 off-season it changes nothing, and the unchanged-games guard passes.
    - Computing 2026's features through the append path reproduces the cached features for all 218 games.
    - A test covers the guard.
- **End-of-season path tested.** After the Grand Final, a run writes results and ratings only, with no predictions or sims, as v1 does.

## 8. What remains before the switch PR (Phase 5)

1. **Merge this branch to `main`** so `model_v2.yaml` starts shadow running (§7). Watch the first runs' logs (`data_files/model_v2/logs/weekly_runs.csv`).
   - After Round 12: `Rscript scripts/model_v2/eval/shadow_2027.R run 2027`, then `decide 2027` (rule M).
2. **First 2027 rounds:**
   - check `lineup_flags` in the run log against the 2027 sub / interchange format;
   - check the Opening Round fixture handling, if 2027 has one: `AFLM.rds$predictions` currently starts at Round 1 with 207 H&A games, the same as the AFL fixture.
3. **Full `quarto render`** of the site against the v2 folder, on a machine with Quarto.
4. **Optional presentation choices for the owner:**
   - the ELO spread (§2);
   - fixing v1's EF pairing (§1.1) while v1 is live;
   - pointing `weekly_monash_tips.R` at `Margin.SD` for the gauss SD (the v2 `predictions.csv` carries it).
5. **The switch PR** (not part of this work, and it needs the owner's go-ahead):
   - set `MODEL_VERSION=v2` in `data_process.yaml`;
   - have `weekly_data_process.R` dispatch to `run_weekly_v2(v2_inputs_from_v1(dat$results, dat$fixture, season))` with the output folder set to `data_files/processed-data/` and `raw-data/`, keeping v1 in place;
   - roll back by flipping the flag.

## 9. The switch (17 December 2026)

v2 became the published model in the off-season, ahead of the plan's ~10 March date. Nothing was gained by waiting:

- there are no games to compare v1 and v2 on until March;
- Monash and Squiggle don't score anything until Round 1;
- going live now gives three months for any problem to show up before it matters;
- the shadow run in March would have produced exactly the same pre-season predictions.

**How it works.**

- `MODEL_VERSION: v2` in `data_process.yaml`. Rollback is setting it to `v1`.
- `weekly_data_process.R` fetches and cleans the data as before and runs v1's Elo, whose columns are kept for games before 1990. When the flag is `v2`, it then hands `dat$results` and `dat$fixture` to `run_weekly_v2_live()` and skips v1's predictions, sims and saving.
- v2 writes the live files: `processed-data/` and `raw-data/`, through `write_v2_outputs(raw_dir =)`.
- Finals-week placeholder teams are dropped from the fixture before v2 sees it.
- `weekly_monash_tips.R` uses `Margin.SD` for the gauss SD when it is there, and 40 otherwise.
- `model_v2.yaml` skips its own weekly run while v2 is live, since the main run writes the shadow and run logs. The cache refresh and the v2 tests still run in it.
- v2's `AFLM.rds`, `AFLM_sims.rds` and history files keep v1's structure, so v1 can read them after a rollback.
- v2 doesn't write `AFLM_finals_sims.rds`. Nothing reads it; the last v1 copy stays in place.

**Checked before the PR, end to end in a separate worktree, with the GitHub fitzRoy (1.9.0.9000) that the workflow installs:**

1. The full pipeline with `MODEL_VERSION=v2` ran cleanly in about 3 minutes, including the live AFL fetches.
2. The live data-integrity tests (`tests/run_tests.R`) pass on the v2-written files: 52 / 52.
3. Every live file keeps v1's columns in order, with the same row counts and only the agreed extras.
4. Both site data pages render from the v2-written `processed-data/`.
5. The Monash gauss table gets SDs of 34-37 instead of 40.
6. **Rollback:** running the pipeline again with `MODEL_VERSION=v1` on top of the v2-written files works. v1's outputs come back, and the live tests pass.

**Rating scale (decided).** Keep 1500 + rating in points.

- The difference between two teams' ratings is then their expected margin at a neutral ground. For example, Geelong 1522 against Essendon 1471 is about Geelong by 51. That is easy to explain on the site.
- Stretching it to v1's spread (SD 24 against 16) would only make the numbers look familiar, and would break that reading.
- The site shows ELO as a number and a change, with no fixed colour scale. Nothing on it depends on the spread.
