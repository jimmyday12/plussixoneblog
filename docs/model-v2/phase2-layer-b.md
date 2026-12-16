# Phase 2: Layer B (lineups)

Phase 2 adds a lineup adjustment (Layer B) on top of the Layer A backbone. The
design is `phase1b-venue-values.md` §11, as amended by `phase1c-layer-a.md`
§11-12. Generated tables are in `phase2-results.md`; this document summarises
them and gives a recommendation for the production switch.

**Headline.** By the pre-written rules, B1 (named lineups) is adopted, and form
is dropped from both Layer A and Layer B. On 2013-2016, the window B1 was
tuned on, it gains +15.3 bits over Layer A (90% lower bound +0.0052 nats a
game). On held-out seasons the gain is smaller and not significant. On
2021-2026 it is negative:

| | 2017-26 bits | 2017-26 MAE | 2021-26 bits | 2021-26 MAE |
|---|---|---|---|---|
| **B1, named lineups (`p2_b1`, ships by the rules)** | **329.4** | **26.000** | **203.4** | **26.008** |
| B1, expected lineups (`p2_b1_exp`, level ii) | 330.3 | 26.061 | 214.3 | 25.878 |
| B2, glmnet residual layer (`p2_b2`, not shipped) | 338.5 | 25.905 | 213.0 | 25.801 |
| Layer A, no form (`p2_a`, level iii) | 324.0 | 26.172 | 212.2 | 25.981 |
| `p1c_final` | 322.9 | 26.177 | 211.3 | 25.988 |
| `p1b_final` | 324.6 | 26.179 | 213.8 | 25.985 |
| Phase 1 combined | 322.4 | 26.214 | 211.6 | 26.046 |
| v1 (preseason fix) | 276.2 | 26.852 | 191.5 | 26.635 |
| Squiggle Punters | 342.2 | 25.56 | 229.2 | 25.71 |
| Squiggle top model (MoS 2017-26; Punters, s10, MoS 2021-26) | 324.2 | 26.26 | 225.0 (s10) | 25.71 |
| Squiggle Aggregate | 321.9 | 26.12 | 219.4 | 25.76 |

These are the differences in total bits and mean absolute error, bootstrapped
by round (90% intervals):

| B1 (`p2_b1`) against | 2017-26 Δ bits | 2017-26 Δ MAE | 2021-26 Δ bits | 2021-26 Δ MAE |
|---|---|---|---|---|
| `p1c_final` | +6.5 [−8.5, +21.5] | −0.177 [−0.394, +0.033] | −7.8 [−19.8, +4.0] | +0.020 [−0.251, +0.296] |
| `p1b_final` | +4.8 [−11.0, +20.2] | −0.179 [−0.395, +0.028] | −10.4 [−23.0, +2.5] | +0.023 [−0.260, +0.307] |
| v1 (preseason fix) | +53.2 [26.6, 80.7] | −0.853 [−1.251, −0.448] | +11.9 [−8.6, +32.6] | −0.627 [−1.127, −0.136] |
| Layer A (`p2_a`) | +5.4 [−9.8, +20.3] | −0.172 [−0.383, +0.038] | −8.8 [−21.2, +3.3] | +0.027 [−0.253, +0.310] |

In short:

- **Do lineups help?**
  - Yes in 2013-2016, where B1 was tuned.
  - Probably yes held out: +5 to +6 bits and −0.17 MAE, though the bits intervals span zero.
  - No over 2021-2026. The loss there comes almost entirely from 2021 (−7.8 bits) and 2026 (−4.5 bits). In those seasons the lineup delta had almost no relation to results.
- **At each fallback level:**
  - (i) named lineups: +5.4 bits held out [−9.8, +20.3], −8.8 recent.
  - (ii) expected lineup, last game's 22 with its own smaller β: +6.2 [+0.9, +11.7] held out, +2.1 [−2.2, +6.4] recent, −0.11 MAE in both. It is the only level whose held-out interval excludes zero.
  - (iii) none: identical to Layer A, game for game, by construction.
- **Form.** Once lineups are in, the joint tuning drives the form learning rate to exactly 0. Without lineups, form costs 1.1 bits on 2013-2016. By the bootstrap rule, form is not adopted anywhere. The shipped backbone is `p1c_final` with `fast = "none"` and the walk-forward width. It scores +1.1 bits [−4.2, +6.6] against `p1c_final` held out.

## 1. Method

### 1.1 Player values (`models/lineups.R`, `eval/lineup_analysis.R`)

Each player's value is a recency-weighted rate of AFL Player Rating points per
full game on the ground, shrunk toward a replacement rate:

`rate = (Σ d^j RP_j + n0·r) / (Σ d^j TOG_j + n0)`, where j counts the player's games back from the most recent.

- A debutant has no history, so his rate is `r`.
- 2020 rating points are divided by 0.8, because quarters were shortened that season.
- Player IDs are global, so a traded player keeps his history.

The parameters come from a player-level analysis on 2012-2016 only: predict each
player's next-game rate in 2013-2016, scored by TOG-weighted squared error.
The rule was written in the script before it ran:

- `r` = 9.31. This is the realised rate of debutants in their first 10 games: players first seen in 2013 or later, 2,997 player-games. The league rate is 11.67.
- `d` = 0.95 and `n0` = 2 came from the grid. Error 36.0, against 37.6 with almost no use of history.

### 1.2 Lineup delta

For team t in game g, at the cut-off of g's round:

- **Named value:** Σ rate × expected TOG share over the named team, with emergencies dropped.
  - A player's expected TOG share is his recency-weighted TOG. It is 0.8 for a new player and 0.3 for a flagged substitute.
  - The shares are rescaled to 18 on-field players.
- **Typical value:** for each of the team's last N games, Σ rate × actual TOG (rescaled to 18), averaged over the N games.
  - These are the lineups the Layer A rating was earned with, valued at today's rates.
- **L = named − typical**, in rating points a game. L = 0 means "trust Layer A".
- **Expected L** uses the team's previous game's 22 instead of the named team.
- Every value and roster is computed from games before the round's first game, matching the harness's "round" mode. The only input taken from the game itself is its named team.
- **Leakage tests** (`test-phase2.R`):
  - Perturbing later results leaves every earlier feature identical, including features for games in the same round.
  - Changing one game's named team moves only that game's named-level features.

A descriptive check on 2013-2016: the named ΔL (N = 8) has a correlation of 0.19 with `p1c_final`'s margin residual, at 0.84 points per rating point. For the expected level it is 0.05 and 0.28.

### 1.3 B1 and B2

- **B1** (`shots_ratings.R`):
  - `V += beta_lu · (L_home − L_away)` in shots, at prediction time only.
  - The pass (the ratings) never sees L, so Layer A is earned with the lineups that actually played. With no lineup, the prediction is Layer A exactly.
  - Each game falls back named → expected → none when a level is missing, and records `lineup_source`. Any error gives "none".
- **B2** (`models/lineup_ml.R`):
  - A tidymodels residual layer on Layer A's margin residual.
  - Features: the backbone's expected margin, and home − away ΔL, top-5 change, and the key / ruck / midfield / general splits. Each side's number of changes and debutants are also included.
  - Season CV within 2013-2016 (assessed on 2014, 2015 and 2016) picked glmnet, with CV MAE 28.82 against the backbone's 29.63. xgboost scored 29.08.
  - It is refitted at each season start on 2013 to the season before.

### 1.4 Fallback levels

Each level is its own harness run:

- (i) `p2_b1`: named lineups.
- (ii) `p2_b1_exp`: last game's 22, with its own coefficient `beta_lu_exp`.
- (iii) `p2_b1_none`: no lineups.
- `p2_prod`: the production chain, named → expected → none per game.

The history always uses the lineups that played; only the predicted round changes.

Two limits on what the backtest can show:

- Historical lineups are the teams that played, so late changes count as "named". Level (i) is therefore slightly optimistic against a Thursday-night team.
- No historical injury lists exist, so level (ii) has no "known outs".

### 1.5 Windows, harness and rules

- **Windows:**
  - 2012 is burn-in for player values.
  - Everything was tuned on 2013-2016 only.
  - Held out is 2017-2026, recent is 2021-2026, and the report also has 2012-2026 by season.
- **Harness:** every run uses the unchanged harness (`walk_forward`, `scorecard`, `squiggle_reference`) with 4,000 samples a game and walk-forward width `width_wf = 10`.
- **Selection rule** (`tune_shots.R`, `ADOPT_BOOT_*`, as amended in `phase1c-layer-a.md` §11):
  - A component is adopted only if the round-block bootstrap of its per-game log-loss gain over 2013-2016 has a 90% lower bound above 0. That is the 10% quantile of 5,000 resampled mean gains.
  - The per-game log loss comes from the fast walk-forward, the objective the parameters were tuned on.
  - For B2, which has no fast path, the rule uses harness rows from 2014-2016.
- **Pre-registration:** all rules were committed before any Phase 2 harness run (commits `4bd2aa3`, then the rule outcomes in the next commit). The rule outcomes are in `tuning/shots_p2_rules.json`.

## 2. Tuned parameters (2013-2016)

| config | tuned | 2013-16 log loss |
|---|---|---|
| `p2_n4` / `p2_n8` / `p2_n16` (β alone on `p1c_final`) | β = 0.208 / **0.244** / 0.225 | 0.53955 / **0.53544** / 0.53619 |
| `p2_b1_form` (β + form, N = 8) | β = 0.253, **fast_k = 0**, fast_decay 0.485, fast_carry 0.377 | 0.53364 |
| `p2_b1_noform` (β, fast = none) | β = 0.253 | 0.53364 |
| `p2_b1_exp` (expected level, on `p2_b1_noform`) | β_exp = 0.103 | 0.54481 |
| Layer A (`p1c_final`, fast = none) | (none) | 0.54646 |
| `p1c_final` | (none) | 0.54734 |

β = 0.253 shots per rating point is about 0.92 points of margin per rating
point. A one-player swap of 8 rating points moves the predicted margin by
about 7 points. Over 2017-2026, B1's mean absolute adjustment is 4.7 points a
game in later rounds and 7.0 in round 1.

## 3. Selection rules: what was decided

| rule | 2013-2016 result | adopted |
|---|---|---|
| typical-22 window | N = 8 (lowest log loss of 4, 8, 16) | N = 8 |
| F: form with lineups (`p2_b1_form` vs `p2_b1_noform`) | +0.00000 nats/game (fast_k tuned to 0) | no |
| F: form without lineups (`p1c_final` vs fast = none) | −0.00088 [−0.00295, +0.00121] (−1.1 bits) | no |
| L: B1 vs Layer A | **+0.01282 [+0.00523, +0.02068] (+15.3 bits)** | **yes** |
| level (ii): expected beats none | log loss 0.54481 vs 0.54646 | yes |
| level (iii): B1 backbone with no lineup vs Layer A | 0.54646 vs 0.54646 (the same model) | B1 backbone (= Layer A) |
| B2 vs its base (harness, 2014-2016) | +0.01326 [+0.00337, +0.02298] (+11.9 bits) | yes |
| B1 vs Layer A (harness, 2014-2016) | +0.01500 [+0.00643, +0.02349] (+13.4 bits) | yes |
| B1 or B2, when both pass: larger 2014-2016 gain | B1 +0.0150 vs B2 +0.0133 | **B1 ships** |

**Form.** The plan in `phase1c-layer-a.md` §11 was to tune form jointly with β,
with `fast = "none"` as a candidate.

- With lineups, form vanishes: the optimiser sets `fast_k` to exactly 0, so `p2_b1_form` and `p2_b1_noform` make identical predictions.
- Without lineups, form does not help in 2013-2016 either.
- Form is off in both the Layer A backbone and Layer B.

## 4. Scorecard and bootstraps

The headline tables are above. The full views (bits, MAE, tips, log loss,
Brier, score RMSE) and every bootstrap against `p2_a`, `p1c_final`,
`p1b_final` and v1 in four windows are in `phase2-results.md`. Squiggle
reference lines use Squiggle's own game counts.

| run − v1, 2017-26 | Δ bits [90%] | Δ MAE [90%] |
|---|---|---|
| `p2_b1` | +53.2 [26.6, 80.7] | −0.853 [−1.251, −0.448] |
| `p2_b1_exp` | +54.1 [31.7, 77.7] | −0.792 [−1.128, −0.447] |
| `p2_b2` | +62.4 [35.2, 89.9] | −0.947 [−1.341, −0.545] |
| `p2_a` | +47.9 [26.2, 70.4] | −0.681 [−1.009, −0.345] |
| `p1c_final` | +46.8 [23.1, 71.2] | −0.675 [−1.020, −0.322] |
| `p1b_final` | +48.4 [25.1, 72.3] | −0.673 [−1.013, −0.325] |

**By season.**

- B1 beats Layer A in 11 of 15 seasons. It loses in 2019 (−1.6 bits), 2021 (−7.8), 2025 (−1.3) and 2026 (−4.5).
- Best seasons: 2017 (+8.3 bits) and 2015 (+4.9).
- In 2021 the regression slope of Layer A's residual on ΔL is −0.005 points per rating point, and in 2026 it is 0.125. B1 applies about 0.91. In 2014, 2016, 2017, 2018 and 2023 the realised slope is 0.9 to 1.3.

## 5. Fallback levels

| level | run | 2013-16 bits | 2017-26 bits | Δ vs Layer A [90%] | Δ MAE | 2021-26 Δ bits | 2021-26 Δ MAE |
|---|---|---|---|---|---|---|---|
| (i) named | `p2_b1` | 187.4 | 329.4 | +5.4 [−9.8, +20.3] | −0.172 | −8.8 | +0.027 |
| (ii) expected | `p2_b1_exp` | 175.2 | 330.3 | **+6.2 [+0.9, +11.7]** | −0.111 | +2.1 | −0.103 |
| (iii) none | `p2_b1_none` | 173.3 | 324.0 | 0 (identical) | 0 | 0 | 0 |
| chain (i) > (ii) > (iii) | `p2_prod` | 187.4 | 329.4 | +5.4 | −0.172 | −8.8 | +0.027 |

- **Level (iii)** is identical to Layer A in every game: a test checks this, and so does the report (`p2_b1_none` vs `p2_a`, every probability).
  - So the model is never worse than (iii) when lineups are missing.
  - When a team's lineup or player data is missing or broken, its games get Layer A's prediction.
  - In the chain run, the nine 2012 Round 1 games had no previous game and used "none". Every other game had a named team.
- **Level (ii)** is the Wednesday (Monash-deadline) prediction. It is a small but consistent gain: +6.2 bits held out with an interval above zero, and +2.1 recent.
- **Failure handling** (tested):
  - `lineup_features_safe()` returns no lineup columns when anything fails, which gives level (iii) for every game.
  - `lu_round_features()` catches errors per team.
  - `sr_lineup_term()` treats a broken table as "none".

## 6. Where lineups matter

**By size of |L_home − L_away|** (named, rating points; B1 − Layer A):

| group | games 17-26 | 2017-26 Δ bits [90%] | Δ MAE | 2013-16 Δ bits |
|---|---|---|---|---|
| < 4 | 934 | +1.1 [−1.9, +4.1] | −0.10 | +0.6 |
| 4-8 | 627 | −2.1 [−9.0, +4.9] | −0.20 | +5.6 |
| 8-12 | 319 | **+8.7 [+0.6, +16.9]** | **−0.95 [−1.73, −0.17]** | −2.4 |
| 12+ | 183 | −2.3 [−12.3, +7.0] | +0.90 | +10.3 |

- In 2013-2016 the gain came mostly from the largest deltas.
- Held out, the 8-12 group gains clearly, and the 12+ group loses. In the very largest swings, B1 over-reacts.
- Large deltas are often rested players, end-of-season list management, or a sub's minutes that the rating-point rate overstates.

**Round 1 and early rounds** (held out, B1 − Layer A):

| group | games | Δ bits [90%] | Δ MAE |
|---|---|---|---|
| Round 1 (with Opening Round) | 101 | −0.2 [−3.2, +2.5] | −0.19 |
| rounds 2-4 | 259 | **+6.0 [+1.0, +10.8]** | −0.49 |
| rounds 5-8 | 358 | −0.1 [−6.3, +6.2] | −0.37 |
| later rounds and finals | 1,345 | −0.2 [−12.5, +12.2] | −0.06 |

- Round 1 has the largest lineup terms (mean |adjustment| 7.0 points, against 4.7 later), because the typical 22 is last season's.
- Even so, Round 1 gains nothing, so the switch before Round 1 neither helps nor hurts there.
- Rounds 2-4 are where B1 earns most of its held-out gain.
- The expected level gains +3.3 [+1.5, +5.0] in rounds 2-4.

## 7. Home bias at the known grounds (2017-2026, predicted − actual, points)

| group | games | `p1b_final` | `p1c_final` | `p2_a` | `p2_b1` | `p2_b1_exp` | `p2_b2` |
|---|---|---|---|---|---|---|---|
| West Coast at Perth Stadium | 98 | 9.81 | 10.31 | 9.99 | **12.13** | 9.86 | 8.26 |
| Fremantle at Perth Stadium | 98 | 6.32 | 6.22 | 6.02 | 7.28 | 6.39 | 4.73 |
| Geelong at Kardinia Park | 84 | −5.38 | −5.29 | −5.59 | −4.57 | −5.38 | −5.71 |
| Carlton (all home games) | 109 | 5.89 | 6.21 | 5.89 | 5.92 | 5.89 | 2.26 |

- Lineups do not fix the team- and ground-specific home biases.
- B1 makes the WA bias worse: West Coast at home goes from 10.0 to 12.1, and Fremantle from 6.0 to 7.3.
- B2 looks better, but only because it shifts every team (see §9).
- The league-wide home bias held out is 2.20 points for Layer A and 2.37 for B1.

## 8. Calibration, coverage, PIT

- **Calibration** (held out, favourite's probability against how often it won):
  - B1's largest gap is −0.041 in the 0.5-0.6 bin. Its near-coin-flip calls are slightly overconfident.
  - Layer A's gaps are all within ±0.03.
  - B2's are within ±0.015.
- **Coverage** (held out, margin, 50 / 80 / 95):
  - B1: 0.541 / 0.808 / 0.950.
  - Layer A: 0.537 / 0.810 / 0.952.
  - The width (walk-forward, L = 10, refitted on the backbone's residuals) is unchanged by the lineup term.
  - B1's simulated margin SD (34.1) is now a little further above the actual error SD (33.2, from 33.3).
- **PIT:** margin tails are 0.102 for B1 and 0.103 for Layer A (target 0.10). The deciles are in `phase2-results.md`.
- **CRPS of the margin** (held out): 18.63 for B1, 18.71 for Layer A, 18.52 for B2.

## 9. Ablations and diagnostics

| run | what | 2013-16 bits | 2017-26 bits | Δ vs `p2_a` | 2021-26 Δ |
|---|---|---|---|---|---|
| `p2_n4` | lineups on `p1c_final` (form kept), N = 4 | 180.7 | 323.1 | −0.9 | −9.6 |
| `p2_n8` | same, N = 8 | 185.8 | 325.9 | +1.9 | −11.7 |
| `p2_n16` | same, N = 16 | 185.2 | 325.3 | +1.2 | −10.3 |
| `p2_b1` | N = 8, form off (shipped) | 187.4 | 329.4 | +5.4 | −8.8 |
| `p2_b2` | glmnet residual layer | 185.2 | 338.5 | +14.5 [−1.1, +30.8] | +0.8 |
| `p2_wfbeta` ⚑ | B1, β refitted each season on the trailing 4 seasons | 186.9 | 329.4 | +5.4 [−7.9, +18.6] | −7.7 |

- **Form against lineups.** Keeping `p1c_final`'s form under lineups (`p2_n8`) is 3.5 bits worse held out than dropping it (`p2_b1`). This agrees with the 2013-2016 decision.
- **Window.** N = 4 is clearly worse in both windows. 8 and 16 are close.
- **B2.** B2 scores best held out (+14.5 bits, −0.27 MAE), but it did not ship: the pre-written rule picks the larger 2014-2016 gain, and that is B1. It should not be read as "B2 is the better lineup model":
  - Its fitted adjustment averages −2.5 points a game held out (−5.0 in 2014-2016).
  - So most of its held-out gain is the glmnet intercept learning the league-wide home over-prediction. B2's home bias held out is −0.3, against Layer A's +2.2.
  - Its lineup content is a smaller part of the gain.
- **Walk-forward β ⚑.** This run was added after the held-out results were seen, to test whether the recent shortfall is β drift.
  - The refitted β falls from 0.33 (2019) to 0.06-0.10 (2022-2025).
  - It does not recover 2021-2026 (−7.7 against −8.8). The losses are in particular seasons where the lineup signal vanished (2021, 2026), not a slow drift.
  - The 2021 β was fitted on 2017-2020, before the collapse.
  - It is not a candidate.
- **Data note.**
  - 2021 is the first season with a 23rd player (the substitute). Only 78% of 2021 team-games have the sub flagged in the lineup data, against 100% in 2022-2025.
  - In 2026 no sub is flagged, and low-TOG players are about a third as common (130 against about 440 player-games under 40% TOG). That fits five interchange players rather than a sub.
  - Both breaks line up with the two seasons where the lineup signal disappears. This is descriptive only; nothing was changed because of it.

## 10. Flags

- **`p2_wfbeta`** (⚑) and the **realised-slope-by-season table** (⚑) were added after the held-out results were seen. They are diagnostics, not candidates, and nothing was chosen from them.
- **The B2 intercept analysis** (§9) and the **sub-flag data check** were made after the held-out results were seen. They are descriptive only.
- **`lineup_features_safe()`** and its test were added after the harness runs. It is a production wrapper and changes no backtest.
- **Design limits**, set before any run:
  - Level (ii) has no known outs, because there are no historical injury lists.
  - Named lineups are the teams that actually played.
- No config was added, re-tuned or chosen after seeing 2017-2026 results.

## 11. Recommendation for the production switch

**By the pre-written rules, switch Layer B1 on:**

- the backbone is `p1c_final` with form off and the walk-forward width (`p2_a`);
- B1 uses named lineups (β 0.253, N = 8);
- the chain falls back per game to the expected lineup (β_exp 0.103), then to Layer A.

The §5 go criterion ("Layer B only switches on if it beats Layer A in the
walk-forward backtest") is met by the pre-registered 2013-2016 test. The
held-out point estimates agree: +5.4 bits and −0.17 MAE against Layer A, and
+53 bits and −0.85 MAE against v1.

The held-out evidence is weaker than the tuning window, though:

- The bits gain is not significant.
- 2021-2026 is −8.8 bits against Layer A, driven by two seasons with lineup-rule changes.
- In the very largest lineup swings, B1 over-reacts.
- v2 with B1 still beats v1 in both windows: +53 and +12 bits.

This document does not overrule the rules on test seasons. Every historical
season has now been looked at, so the alternatives cannot be judged on
history again without being post hoc. These are:

- a smaller β;
- the expected level's β for all games;
- B2 without an intercept, or B1 + B2;
- a cap on |L|.

Instead, pre-register them now and run them **in shadow through 2027**. The
2027 season is the first clean test. The `lineup_source` column and the
`p2_a` (Layer A) predictions should be logged every round, so the switch can
be judged on 2027 rounds. If B1 trails Layer A by more than a pre-set margin
at mid-season, turn it off; `lineup = "none"` reproduces Layer A exactly.

If the lower-risk option is preferred, the alternative is to ship level (ii)
only. That is the one held-out-significant gain: +6.2 [+0.9, +11.7], and +2.1
recent. But that choice would be made on test seasons, so it needs to be an
explicit, flagged decision by the model owner, not something this analysis
selects.

**Decision taken (16 December 2026):** the recommendation above has been
adopted. The production config is fixed in `eval/shadow_2027.R`
(`v2_production_params()`, saved to `tuning/v2_production.json`). The 2027
shadow alternatives and the mid-season and end-of-season rules are
pre-registered in `phase2-preregistration-2027.md`. Two new switches support
them, both off by default: `lu_cap` in `shots_ratings.R` and
`intercept = FALSE` for B2.

## 12. What is needed before Round 1 (17 March 2027)

1. **Data feed (Layer B inputs).**
   - Each run: `fitzRoy::fetch_player_stats_afl` for completed rounds and `fetch_lineup_afl` for the upcoming round, cached as in `data/player_stats.R`.
   - Then `lu_player_games()` → `lineup_features_safe()` → `add_lineups()`.
   - Team names go through `canonical_team()`; players are matched on AFL `playerId`.
   - Rows marked `EMERG` are dropped. Fewer than 18 named players means the expected level is used.
2. **Timing.**
   - The Wednesday Monash run uses level (ii).
   - Teams are announced on Thursday night, so level (i) needs a Thursday-night run (or the next scheduled run) after selection. That is a workflow change in `.github/workflows/`, outside this phase.
   - Write `Lineup.Source` (named / expected / none) to the outputs, as planned in research-and-plan §5.
3. **Round 1 2027.**
   - The typical 22 will be the last 8 games of 2026, valued at end-of-2026 rates.
   - The expected level would be each club's last 2026 game, including retired and delisted players. Before Round 1, drop players not on a 2027 list, using the AFL player list from fitzRoy. Historically Round 1 gained nothing from lineups, so this is about avoiding harm.
4. **Substitute and interchange rules.**
   - Confirm the 2027 rules: whether there is a sub and how it is flagged in `fetch_lineup_afl`.
   - Set `e_sub` handling to match. The 2021 and 2026 breaks are the main held-out risk.
5. **Shadow and replay (Phase 4).** Replay 2026 through the v2 workflow with lineups, then run the 2027 pre-registered alternatives in shadow (§11).
6. **Tests.** `Rscript tests/model_v2/run_tests.R` (now including `test-phase2.R`) in the v2 workflow.
7. **Nothing in the live pipeline changed** in this phase: `scripts/weekly_data_process/`, `.github/workflows/`, `data_files/processed-data/` and `data_files/raw-data/` are untouched.

## 13. Reproduce

```bash
scripts/model_v2/setup/install_r.sh                      # if tidymodels/xgboost missing
Rscript scripts/model_v2/eval/lineup_analysis.R           # value parameters (2012-2016) + lineup_features.parquet
Rscript scripts/model_v2/eval/tune_shots.R p2_n4 p2_n8 p2_n16 p2_b1_form p2_b1_noform p2_b1_exp
Rscript scripts/model_v2/eval/run_shots_backtest.R p2_rules          # rule outcomes, before any run
Rscript scripts/model_v2/eval/run_shots_backtest.R p2_a p2_b1 p2_b1_exp p2_b1_none p2_prod p2_n4 p2_n8 p2_n16
Rscript scripts/model_v2/eval/run_shots_backtest.R p2_b2_tune p2_b2
Rscript scripts/model_v2/eval/run_shots_backtest.R p2_wfbeta         # ⚑ diagnostic
Rscript scripts/model_v2/eval/run_shots_backtest.R report_2
Rscript tests/model_v2/run_tests.R
```
