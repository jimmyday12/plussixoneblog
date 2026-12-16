# Model v2 Phase 1: scoring-shot attack/defence ratings (Layer A)

December 2026. First Phase 1 experiment. Generated tables (every number
below, and more): `phase1-shots-results.md`. Code:
`scripts/model_v2/eval/models/shots_ratings.R` (model),
`models/residual_ml.R` (tidymodels residual layer), `tune_shots.R` (tuning),
`run_shots_backtest.R` (runner). Per-game backtests:
`data_files/model_v2/backtests/shots_<run>.parquet`.

## Headline

All numbers are walk-forward by round, through the Phase 0 harness, against
v1 Elo with the preseason fix. Parameters were tuned on 2000-2016 only.

| View | Model | Bits | MAE | Δ bits vs v1 [90% CI] | Δ MAE vs v1 [90% CI] |
|---|---|---|---|---|---|
| 2017-2026 held out (2,063 games) | v1 | 276.2 | 26.85 | | |
| | Shots ratings (as specified) | 314.9 | 26.41 | +38.7 [+11.2, +67.0] | −0.44 [−0.83, −0.06] |
| | **Shots, venue (a)+(b), team conversion** | **322.4** | **26.21** | **+46.2 [+21.9, +70.4]** | **−0.64 [−0.98, −0.29]** |
| 2021-2026 recent (1,280 games) | v1 | 191.5 | 26.64 | | |
| | Shots ratings (as specified) | 207.1 | 26.21 | +15.6 [−5.5, +37.1] | −0.43 [−0.91, +0.04] |
| | **Shots, venue (a)+(b), team conversion** | **211.6** | **26.05** | **+20.1 [+1.5, +38.8]** | **−0.59 [−1.02, −0.18]** |
| 2012-2026 (3,097 games) | v1 (baseline) | 473.4 | 28.09 | | |
| | **Shots, venue (a)+(b), team conversion** | **544.6** | **27.16** | **+71.2 [+40.9, +101.3]** | **−0.93 [−1.22, −0.63]** |

The intervals come from a bootstrap of the per-game differences, resampling
whole rounds (5,000 draws). Squiggle reference lines for the same games:

| 2017-2026 | Bits | MAE | | 2021-2026 | Bits | MAE |
|---|---|---|---|---|---|---|
| Punters | 342.2 | 25.56 (2019+) | | Punters | 229.2 | 25.7 |
| Matter of Stats | 324 | 26.3 | | s10 | 225 | 25.7 |
| **Shots, (a)+(b), team conv** | **322.4** | **26.21** | | Matter of Stats | 223 | 26.0 |
| Aggregate | 321.9 | 26.12 | | Aggregate | 219.4 | 25.8 |
| Spline | 311 | 26.5 | | **Shots, (a)+(b), team conv** | **211.6** | **26.05** |
| PlusSixOne (published) | 237.1 | 27.07 | | PlusSixOne (published) | 160 | 27.1 |

The backbone is roughly level with the Squiggle Aggregate over the ten
held-out seasons. It ranks 1st-5th on bits each season from 2017 to 2022,
but 14th-19th in 2023-2026, when the field got stronger. Recently it sits
about 8 bits behind the Aggregate and about 17 behind Punters, which is the
gap Layer B (lineups) is meant to close.

## Method

### Ratings (scoring shots)

Each team has an attack rating A and a defence rating D, in scoring shots
per full-length game. Higher is better for both.

- Expected shots: `E_home = mu + A_home − D_away + V/2` and
  `E_away = mu + A_away − D_home − V/2`. `mu` is the league mean shots per
  team-game, an exponentially weighted average updated after every game
  (`mu_alpha`). `V` is the venue/travel term, in shots.
- Update: with `e = actual − expected`, `A_home += K e_home`,
  `D_away −= K e_home`, and the same for the away side. A and D are then
  re-centred on the active teams, so the scoring level lives only in `mu`.
  `K = k`, multiplied by `k_final` in finals.
- Between seasons, A and D shrink toward 0 by `carry`. This happens
  **before** a season's first prediction (`sr_regress()` at predict time,
  and in the pass when the first game of the new season is processed). It
  fixes v1's preseason quirk; a test checks it.
- Every team starts at 0 in 1990 (10 years of burn-in before the tuning
  window). Gold Coast (2011) and GWS (2012) start at `−expansion` for both
  A and D.
- 2020 had 16-minute quarters, announced before Round 1. 2020 games get a
  length factor of 0.8: expectations are multiplied by it, and results
  divided by it before updating.

### Scores

Points = shots + 5 × goals. Conversion is the league goals/shots
(an EW average) plus, as an option, `conv_team_w` × (the team's attacking
conversion form + the opponent's conversion-conceded form). Both forms are
EW averages of residual conversion with rate `conv_team_alpha`. That makes
them heavily shrunk: a ~35-game memory, at 65% weight. The default
("as specified") model uses the league mean only.

### Distribution and outputs

- Shots ~ negative binomial(mean E, size r), joined by a Gaussian copula
  with correlation ρ: the shared game-level term. In the AFL it is
  negative (about −0.25 on shots), because possession is shared. A shared
  positive multiplier can't produce that, which is why it's a copula.
- Goals | shots ~ binomial(shots, conversion).
- r and ρ are fitted walk-forward from the model's own pre-game residuals,
  with weights that decay by `disp_decay` (0.997) per game.
  `var_scale` multiplies the fitted shot variance before r is derived.
- Each game draws 4,000 samples with seed = `seed + game_id`. Results are
  reproducible and don't depend on run order; the global RNG is restored
  afterwards.
- Outputs per game:
  - `prob_home` = P(margin > 0) + ½ P(draw), from the samples;
  - `pred_margin` = the median simulated margin;
  - `pred_home_score` / `pred_away_score` = the analytic means;
  - `score_samples` (4,000 × 2).
- Tests check that the probability and median agree with the samples.
- For tuning, `sr_fast_backtest()` replaces the samples with a normal
  approximation that has the same mean and variance: shot moments, plus
  25 c(1 − c) E for the binomial, plus the copula covariance. It is
  ~100× faster. Over 3,097 games it agrees with the simulator to within
  0.03 in probability, and a test checks it matches the harness exactly.

### Venue term

- **(a)** `V = hga + v_exp × log(home_venue_exp_v1 / away_venue_exp_v1)`,
  i.e. v1's venue-experience ratio.
- **(b)** `V = hga + b_km × (away km − home km)/1000 + b_tz × (away tz −
  home tz) + b_rest × clamp(home rest − away rest, ±7)`, from
  `team_games.parquet`.
- **(a)+(b)**: both together.

`hga` applies to the nominal home team.

### Speed

`shots_ratings_model()` keeps the pass state cached on the history. When
the next step's history extends the cached one (same game ids, same order,
plus later games), only the new games are processed; otherwise it starts
again from 1990. Timings:

- one 2012-2026 backtest with sampling: 0.4-0.9 minutes;
- 2000-2026: under a minute;
- one fast tuning pass over 1990-2016: 0.8 s.

### Tuning (2000-2016 only)

L-BFGS-B on walk-forward-by-round log loss over 2000-2016, with all
parameters scaled to [0, 1] within their bounds (`tune_shots.R`). Each
config is tuned separately. Nothing from 2017-2026 is used for tuning, for
choosing between configs, or for the temperature.

| param | main (as specified) | combined (recommended) | meaning |
|---|---|---|---|
| k | 0.097 | 0.100 | rating change per shot of error |
| carry | 0.64 | 0.60 | share of last season's rating kept |
| expansion | 5.9 | 4.9 | GC/GWS start at −this for A and D (≈ −36 points of margin) |
| mu_alpha | 0.0014 | 0.0014 | league-mean learning rate (per game) |
| var_scale | 0.81 | 0.84 | × fitted shot variance (see Distribution checks) |
| k_final | 1.48 | 1.53 | K multiplier in finals |
| hga | 1.07 | 0.49 | nominal home team, shots (×3.6 ≈ points) |
| b_km | 1.34 | 0.39 | shots per 1,000 km of extra travel |
| b_tz | −0.25 | 0.49 | shots per hour of extra time zones |
| b_rest | −0.09 | −0.09 | shots per day of rest difference |
| v_exp | – | 0.87 | × log venue-experience ratio |
| conv_team_w / alpha | – | 0.65 / 0.028 | team conversion weight / EW rate |
| 2000-2016 log loss | 0.5721 | 0.5698 | |

In shots, a Melbourne team at Perth Stadium gives up about
`1.34 × 2.7 − 0.25 × 2 ≈ 3.1` shots, or about 11 points, under the travel
term (b). Days of rest are close to irrelevant, which matches the 2026
finding.

## Ablations

Each is a separate harness run, tuned on 2000-2016 with the same procedure.

| Run | 2000-16 log loss (tuning) | Held-out bits | Held-out MAE | Recent bits | Recent MAE | Δ bits vs main, held out [90% CI] |
|---|---|---|---|---|---|---|
| Shots ratings (main, venue (b)) | 0.5721 | 314.9 | 26.41 | 207.1 | 26.21 | – |
| Points instead of shots | 0.5754 | 307.1 | 26.40 | 204.8 | 26.26 | −7.8 [−23.7, +8.6] |
| Venue (a) v1 exp ratio | 0.5723 | 320.6 | 26.36 | 213.7 | 26.15 | +5.8 [−6.8, +17.8] |
| Venue (a)+(b) | 0.5705 | 317.5 | 26.33 | 208.3 | 26.14 | +2.7 [−4.1, +9.4] |
| No conversion layer (shots × fixed conversion) | 0.5720 | 316.8 | 26.37 | 206.9 | 26.22 | +1.9 [−1.9, +5.7] |
| Team-level conversion | 0.5714 | 319.3 | 26.31 | 210.5 | 26.15 | +4.4 [−0.5, +9.6] |
| **Venue (a)+(b) + team conversion** | **0.5698** | **322.4** | **26.21** | **211.6** | **26.05** | **+7.5 [−0.5, +15.6]**; MAE −0.20 [−0.32, −0.07] |
| Temperature (T = 1.018, fitted on 2000-16) | – | 314.8 | 26.41 | 207.1 | 26.21 | −0.05 [−0.8, +0.7] |
| Adaptive home advantage (`hga_alpha`) | tuned to 0 | – | – | – | – | not run (identical to combined) |

**What these say**

- **Scoring shots beat points.** The points version is worse on tuning
  loss (0.5754 vs 0.5721) and on held-out bits (−7.8). Its distribution is
  also much worse: 95% intervals cover only 88% of margins.
- **The conversion layer adds no bits** on its own; a fixed league
  conversion does as well for the probability. It matters for the
  **distribution**. Without it, scores take only multiples of ~3.65, so the
  simulated draw rate is 4% (actual 0.9%), and the 95% intervals cover
  only 89% of margins against 94% with the layer. Phase 3 needs simulated
  scores and percentages, so keep it.
- **Team-level conversion helps a little.** It is consistent on the tuning
  window and in both test views (+4.4 bits, −0.09 MAE held out), so it's
  worth having.
- **Venue (a) vs (b).** v1's venue-experience ratio is at least as good as
  travel km + time zones, and better in the recent view (+6.6 bits). The
  two are complementary: (a)+(b) has the best tuning loss of any
  single-change config. Even the recommended model leaves team-specific
  home effects. Held-out mean residual by home team, in points (predicted
  margin − actual):

  | Home team | Bias |
  |---|---|
  | West Coast | +8.1 |
  | Fremantle | +7.5 |
  | Carlton | +6.0 |
  | Geelong | −6.3 |

  The shots model doesn't repeat the Phase 0 issue with GWS and Gold Coast
  at home: they come out at +0.3 and +2.5 held out. v1 over-predicts GWS
  home margins by 3.5 points over 2012-2026.
- **Calibration needs no extra layer.** The logit temperature fitted on
  2000-2016 is 1.018 and changes nothing (−0.05 bits). `var_scale` already
  calibrates the probabilities. The held-out calibration table is within
  ±0.016 in every bin (v1: up to ±0.028).
- **Adaptive home advantage didn't help.** The recommended model
  over-predicts the home margin by about 2.4 points a game from 2012 on.
  Home advantage has fallen from ~9.4 points a game in 2000-05 to ~6 since
  2017. A home-advantage term that drifts walk-forward
  (`h += hga_alpha × (e_home − e_away)`) removes the bias on 2000-2016 but
  makes log loss and MAE worse there (0.5698 → 0.5702 at
  `hga_alpha = 0.002`), so tuning sets it to 0. The bias is mostly
  team-specific (see the table above), which points to per-team venue
  values rather than a league-wide drift.

The recommended config ("combined") was chosen on 2000-2016 tuning loss,
where it is the lowest. In honesty, though, it was assembled after the
single-change ablations had been scored on the test seasons, so its edge
over the main model (+7.5 bits) is mildly optimistic. Its edge over v1
(+46 bits, CI clear of zero) is not in doubt.

## Residual ML layer (tidymodels: xgboost and glmnet)

Plan §2.6 pattern: backbone plus a model on its residual.

- **Model:** `residual_ml.R`, with parsnip `boost_tree()` (xgboost) or
  `linear_reg()` (glmnet) in a recipes/workflows pipeline.
- **Target:** actual margin minus the backbone's expected margin.
- **Features** (20): the backbone's own pre-game view (expected shots,
  expected margin and total, conversion, the venue term, both teams' A and
  D), each team's recent residual "form", km, time zones, rest, the
  venue-experience ratio, the finals flag and the stage of the season.
- **No leakage:** training rows are the backbone's pre-game state for past
  games, recorded during the pass.
- **Tuning:** hyper-parameters tuned once with `tune_grid()`, a 30-point
  space-filling grid, on expanding-window season splits that assess
  2009-2016. Tuning MAE: xgboost 28.89, glmnet 28.88, backbone 28.93.
- **Refitting:** the workflow is refitted at the start of every test season
  on 2000 to the previous season.
- **Applying it:** the adjustment d shifts the simulated margins.

| Held out 2017-2026, vs its backbone | Δ bits [90% CI] | Δ MAE [90% CI] |
|---|---|---|
| + xgboost residual | +2.2 [−2.3, +6.8] | −0.04 [−0.11, +0.03] |
| + glmnet residual | +1.9 [−2.0, +5.8] | −0.02 [−0.08, +0.04] |

On the main (travel-only) backbone, the same layer improved tuning-split
MAE by 0.10-0.18 and held-out bits by about 3-6. Once the backbone has the
venue-experience term and team conversion, most of that disappears: **the
ML layer was mainly rediscovering venue familiarity.**

With the information the backbone already has, there's little left for an
ML layer to find. It should come back in Phase 2, when the features are
genuinely new (lineups, player ratings). The plumbing (tidymodels
workflow, season-split tuning, walk-forward refit, adjusting samples) is
built and tested for that.

## Distribution checks

Recommended model, per game. "Actual" is the RMS of (actual − predicted
mean); "simulated" is the RMS of the per-game simulated SD.

| 2017-2026 | Simulated | Actual |
|---|---|---|
| Total score SD | 27.3 | 28.5 |
| Margin SD | 32.2 | 33.4 |
| Team score SD | 21.7 | 22.6 |
| Home/away score correlation | −0.164 | −0.153 |
| Draw rate | 1.0% | 0.9% |

| Coverage, 2017-2026 | Home score | Away score | Margin |
|---|---|---|---|
| 50% | 0.486 | 0.502 | 0.517 |
| 80% | 0.779 | 0.794 | 0.784 |
| 95% | 0.940 | 0.942 | 0.941 |

- **Correlation and draw rate are right; the distribution is about 4% too
  narrow.** Coverage is a point or two under nominal. The PIT for home
  scores has 14.5% in its lowest decile: home scores come in below
  prediction more often than they should, the same home over-rating seen
  above.
- **Why it's narrow:** the raw shot residuals are 1.2× Poisson (NB size
  ≈ 124), but tuning on log loss picks `var_scale` = 0.84, which collapses
  the negative binomial to Poisson. Win/loss log loss prefers a slightly
  narrow core because the margin distribution has fat tails. The cost of
  the honest width (`var_scale = 1`) is 0.0005 nats a game (~1.5 bits over
  3,000 games).
- **Phase 3:** for ladder and percentage sims, use `var_scale = 1` or a
  fat-tailed margin (see the next steps).
- **Totals:** the predicted total runs 3 points high over 2012-2026.
  `mu_alpha` is slow (~700-game memory) and scoring fell from 2012 to 2019.
  Log loss doesn't see totals, so `mu_alpha` should be tuned on score RMSE
  instead.

## Recommendation

**Adopt as the Layer A backbone**, in the
"venue (a)+(b) + team conversion" configuration (`tuned_params("combined")`).

Against v1 it is better held out and recent, on bits and on MAE, with
bootstrap intervals clear of zero:

- held out: +46 bits, −0.64 MAE;
- recent: +20 bits, −0.59 MAE.

It also produces coherent score distributions, which is what Phase 3
(percentages, Monash gauss SDs) needs. Its 2026 by-round MAE (25.29) is
slightly worse than v1's (25.09); 2026 is the only season of the 15 where
v1's MAE was better.

**Next steps**

1. **Per-team venue values (MoS VPVs). Suggested next experiment.**
   - Each team gets a shrunk per-venue (or per-state) residual, learned
     walk-forward on top of (a)+(b).
   - The biggest systematic errors left are team-specific home effects: the
     WA clubs over-rated by 7-8 points at home since 2018 (Perth Stadium),
     Geelong under-rated by 6 at Kardinia Park.
   - The league-wide home bias of ~2.4 points comes from these, and a
     single drifting term can't fix it.
   - It's cheap (the same pass, plus one more state vector) and pure
     Layer A.
2. Tune `mu_alpha` (and a seasonal reset of `mu`) on score RMSE rather than
   log loss, to fix the 3-point total bias.
3. Then **Layer B (lineups)**. The recent gap to the leaders (8 bits to the
   Aggregate, 17 to Punters) is about what MoS/Wheelo-style player
   information is worth. Use the tidymodels residual layer built here, with
   lineup features.
4. Later, possibly: a scale-mixture (fat-tailed) margin, so the
   distribution can be sharp in the middle and honest in the tails.

## Reproduce

```sh
Rscript scripts/model_v2/eval/tune_shots.R main combined   # ~10-16 min each, writes data_files/model_v2/tuning/
Rscript scripts/model_v2/eval/run_shots_backtest.R          # all runs (~10 min) + phase1-shots-results.md
Rscript tests/model_v2/run_tests.R
```

New packages compared with Phase 0: tidymodels, xgboost, glmnet (plus
lightgbm and bonsai, which are installed but not used yet). They are added
to `scripts/model_v2/setup/install_r.sh`.
