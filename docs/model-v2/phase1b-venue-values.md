# Phase 1b: venue values, totals and distribution width

Second Phase 1 experiment on the shots-ratings backbone
(`scripts/model_v2/eval/models/shots_ratings.R`). It starts from the
Phase 1 "combined" config (venue (a)+(b), team conversion) and tests four
changes:

1. Per-team venue values.
2. Retuned totals.
3. A fat-tailed score distribution.
4. The tidymodels residual layer on the new backbone.

All generated tables are in [`phase1b-results.md`](phase1b-results.md).
This page is the write-up.

Ground rules, as in Phase 1:

- Every parameter is tuned on walk-forward results over 2000-2016 only.
- Results are reported for 2017-2026 (held out), 2021-2026 (recent) and 2012-2026 by season.
- Bootstrap intervals resample per-game differences by round, with 90% intervals and 2,000 resamples.
- Four configs were added after I had seen held-out tables. Each is flagged where it appears and listed in §9.

## 1. Headline

| view | model | bits | MAE | tips | score RMSE |
|---|---|---|---|---|---|
| 2017-2026 held out | **Phase 1b final** | **324.6** | **26.18** | 1424 | **21.73** |
| | Phase 1 combined | 322.4 | 26.21 | 1418 | 21.98 |
| | v1 Elo (preseason fix) | 276.2 | 26.85 | 1407 | – |
| | Squiggle Aggregate | 321.9 | 26.12 | | |
| | Matter of Stats | 324.2 | 26.26 | | |
| | Punters | 342.2 | 25.56 (2019+) | | |
| 2021-2026 recent | **Phase 1b final** | **213.8** | **25.99** | 896 | 21.95 |
| | Phase 1 combined | 211.6 | 26.05 | 890 | 22.05 |
| | v1 | 191.5 | 26.64 | 882 | – |
| | Squiggle Aggregate | 219.4 | 25.76 | | |
| | Matter of Stats / s10 / Punters | 223.2 / 225.0 / 229.2 | 25.97 / 25.71 / 25.71 | | |
| 2012-2026 | **Phase 1b final** | 546.1 | 27.17 | 2178 | 22.43 |
| | Phase 1 combined | 544.6 | 27.16 | 2168 | 22.64 |
| | v1 | 473.4 | 28.09 | 2125 | – |

Bootstrap differences for Phase 1b final (positive bits and negative MAE are better):

| vs | view | Δ bits [90%] | Δ MAE [90%] |
|---|---|---|---|
| Phase 1 combined | 2017-2026 | +2.3 [−1.9, +6.3] | −0.034 [−0.092, +0.024] |
| Phase 1 combined | 2021-2026 | +2.2 [−1.3, +5.5] | −0.061 [−0.138, +0.017] |
| Phase 1 combined | 2012-2026 | +1.4 [−3.4, +6.2] | +0.003 [−0.045, +0.050] |
| v1 | 2017-2026 | +48.4 [+25.1, +72.3] | −0.673 [−1.013, −0.325] |
| v1 | 2021-2026 | +22.3 [+4.5, +40.6] | −0.650 [−1.082, −0.242] |
| v1 | 2012-2026 | +72.7 [+42.6, +102.2] | −0.923 [−1.214, −0.634] |

In short:

- Phase 1b final is a small step up on Phase 1 combined, of the same sign held out and recent. Its intervals include zero.
- The totals fix is clear: held-out total bias goes from +2.3 to −0.3 points and score RMSE from 21.98 to 21.73.
- It edges past the Squiggle Aggregate and matches Matter of Stats on held-out bits.
- It is still about 18 bits short of the Punters held out and about 6 short of the Aggregate recent.
- It beats v1 by a wide margin everywhere.

## 2. Method

### 2.1 Venue Performance Values (VPV)

These follow the Matter of Stats VPV idea. Each team carries a value per
"place", learned walk-forward from the base model's shot-margin residual in
the same pass as the ratings:

- Before a game, the base residual is `r0 = (shots_h − shots_a) − (E_h − E_a)`. Here `E` is the expected shots, including the existing venue term V, but not the VPV.
- The home team adds `+r0` to `S[team, place]`; the away team adds `−r0` to its own. Each also adds 1 to `N[team, place]`.
- The value is `u = S / (N + n0)`. This shrinks it to 0 for a team with few games at a place, and it is exactly 0 for a place the team has never played at.
- At each season rollover, S and N are multiplied by `vpv_decay`.
- The prediction adds `vpv_w · (u_home − u_away)` to V. Because it is in V, it moves the expected shots, the copula draws and the simulated scores, not only the margin.

Places tested:

| `vpv` | place | notes |
|---|---|---|
| `venue` | ground (venues.csv) | closest to MoS |
| `state` | state of the ground | pools Perth Stadium/Subiaco, the MCG/Marvel, etc. |
| `venue_state` | ground, shrunk toward the team's state value | hierarchical |
| `home_away` | team × (home, away) | added after the held-out bias tables (§9) |
| `team` | one value per team | diagnostic: is it "venue" or "form"? |

The values only use earlier games, and the value a game logs does not
depend on its own result (tests in `tests/model_v2/test-phase1b.R`).

### 2.2 Totals

The base model's league mean `mu` had a learning rate (`mu_alpha` 0.0014)
tuned on log loss, which hardly sees totals. Phase 1 showed a +2.3 point
held-out total bias that follows the league's scoring cycles. Two changes:

- `mu_alpha` and `conv_alpha` (league conversion) are retuned on **walk-forward score RMSE** (home and away points) over 2000-2016.
- An optional season reset `mu_reset` moves `mu` toward last season's mean at the rollover.

`sr_fast_rmse()` is the tuning path. A test checks that it equals the
harness's `summarise_scores()$score_rmse` on the same games.

### 2.3 Distribution width

The latent copula normals `z` are scaled by `sqrt(G)`, where `E[G] = 1`:

- `tail_mix = "gamma"` or `"invgamma"` (with `tail_shape`) is a normal scale mixture. The fast path integrates over G with 64 quantile nodes.
- `"t_copula"` (df = `tail_shape`) is harness-only.

These are compared against `var_scale` 0.84 (tuned on log loss) and 1.

Log loss mostly can't see width. So the width configs (`dist_*`, `p1b_sims`)
are tuned on a second objective: `score_logdens`, the walk-forward bivariate
normal log density of (home, away) points under the model's moments.

The harness stores per game:

- CRPS and kernel log scores (bandwidth 3) for margin, total, home and away.
- Coverage of 50/80/95% intervals.
- PIT values.

### 2.4 Tuning chain

Each config in `tune_shots.R` can start from another (`base`) and has its
own objective:

```
combined ──► vpv_venue / vpv_state / vpv_venue_state     (log loss, all params + VPV)
         ──► totals                                       (score RMSE: mu_alpha, mu_reset, conv_alpha)
         ──► tails_gamma / tails_invgamma                 (log loss: var_scale, tail_shape)
         ──► dist_normal / dist_gamma / dist_invgamma     (score logdens)
choose_vpv() = lowest 2000-2016 log loss  ──► p1b_totals (score RMSE)
  ──► p1b_final (log loss, all params except mu_*, conv_alpha + VPV)
  ──► p1b_sims  (score logdens: var_scale; tail only if choose_dist() adopts one)
```

Selection rules were fixed in code before any held-out run:

- `choose_vpv()` picks the lowest 2000-2016 log loss.
- `choose_tail()` adopts a mixture only if it beats combined on log loss.
- `choose_dist()` adopts a mixture only if it beats `dist_normal` by more than 0.001 in mean log density.

## 3. Tuned parameters (2000-2016)

| | combined | vpv_state | totals | p1b_final | p1b_sims |
|---|---|---|---|---|---|
| objective | log loss | log loss | score RMSE | log loss | score logdens |
| vpv_w / n0 / decay | – | 0.129 / 0.5 / 0.3 | – | 0.129 / 0.5 / 0.3 | same |
| mu_alpha | 0.0014 | 0.0012 | 0.0317 | 0.0323 | same |
| mu_reset | 0 | 0 | 0.29 | 0.32 | same |
| conv_alpha | 0.005 | 0.005 | 0.0009 | 0.0009 | same |
| var_scale | 0.838 | 0.844 | 0.838 | 0.842 | **1.095** |
| k / carry | 0.0996 / 0.603 | 0.0953 / 0.608 | as combined | 0.0946 / 0.608 | same |
| hga | 0.493 | 0.471 | | 0.473 | same |
| 2000-16 log loss | 0.56977 | 0.56929 | 0.56980 | 0.56930 | 0.57038 |
| 2000-16 score RMSE | 24.535 | 24.531 | 24.400 | 24.379 | 24.379 |
| 2000-16 score logdens | – | – | – | 9.2126 | 9.1986 |

Two parameters sit on their bounds: `vpv_n0` and `vpv_decay` (0.5 and 0.3,
the lower bounds). Full table for every config:
[`phase1b-results.md` § Tuned parameters](phase1b-results.md#tuned-parameters-2000-2016).

## 4. Ablations (each a separate harness run)

| run | objective | 2000-16 log loss | held bits | held MAE | recent bits | recent MAE | Δ bits vs combined, held [90%] | Δ MAE vs combined, held [90%] |
|---|---|---|---|---|---|---|---|---|
| combined (Phase 1) | log loss | 0.56977 | 322.4 | 26.214 | 211.6 | 26.046 | – | – |
| vpv_venue | log loss | 0.56977 | 322.5 | 26.213 | 211.7 | 26.050 | +0.2 [−0.2, +0.5] | −0.001 |
| **vpv_state** | log loss | **0.56929** | 325.3 | 26.179 | 214.6 | 25.980 | +2.9 [−1.0, +6.7] | −0.034 [−0.091, +0.023] |
| vpv_venue_state | log loss | 0.56977 | 323.3 | 26.208 | 212.3 | 26.038 | +1.0 [+0.4, +1.6] | −0.005 |
| vpv_home_away ⚑ | log loss | 0.56951 | 323.3 | 26.220 | 214.0 | 26.040 | +1.0 [−1.7, +3.7] | +0.006 |
| vpv_team (diagnostic) ⚑ | log loss | 0.56919 | 324.0 | 26.199 | 213.7 | 26.024 | +1.6 [−1.3, +4.7] | −0.015 |
| vpv_mae ⚑ | margin MAE | 0.57000 | 327.1 | 26.165 | 214.5 | 26.019 | +4.8 [+1.9, +7.7] | −0.049 [−0.092, −0.007] |
| totals | score RMSE | 0.56980 | 322.0 | 26.205 | 211.1 | 26.029 | −0.4 [−1.4, +0.6] | −0.008 |
| var1 (var_scale 1) | – | 0.570 | 322.6 | 26.220 | 211.5 | 26.060 | +0.2 [−1.5, +2.0] | +0.006 |
| dist_normal | score logdens | 0.57082 | 322.1 | 26.215 | 211.1 | 26.054 | −0.3 [−3.3, +2.9] | +0.001 |
| dist_gamma | score logdens | 0.57077 | 321.9 | 26.206 | 211.0 | 26.038 | −0.4 [−3.2, +2.5] | −0.008 |
| tcop_4 / tcop_10 | (dist_normal width) | – | 322.7 / 322.9 | 26.215 / 26.213 | 212.1 / 212.0 | 26.05 | +0.4 / +0.5 | ≈0 |
| **p1b_final** | log loss | 0.56930 | 324.6 | 26.179 | 213.8 | 25.985 | +2.3 [−1.9, +6.3] | −0.034 [−0.092, +0.024] |
| p1b_sims | score logdens | 0.57038 | 323.9 | 26.180 | 212.6 | 25.995 | +1.6 [−3.8, +7.0] | −0.034 |
| p1b_coherent ⚑ | alternating | 0.56931 | 323.7 | 26.347 | 212.4 | 26.160 | +1.3 [−2.9, +5.4] | **+0.134 [+0.037, +0.229]** |

⚑ means added after I had seen held-out results (§9).

The tails tuned on log loss (`tails_gamma`, `tails_invgamma`) went to
`tail_shape` 60, which is effectively normal. They are identical to
combined and were not run in the harness separately.

## 5. Venue values: what they found

### 5.1 Per-ground VPVs do nothing

With the full tune, `vpv_venue` sets the weight to 0. `vpv_venue_state` sets
it to 0.03 and gets no gain in 2000-2016 log loss.

A per-team, per-ground effect learned from the shot residual is not
distinguishable from noise once Phase 1's venue terms are in. Those terms
are (a) familiarity (team games at the ground over the last few seasons)
and (b) travel, interstate and time-zone.

### 5.2 The per-state value that helped is mostly "form"

`vpv_state` is the only variant that gained on tuning. But its tuned
shrinkage `n0` is 0.5 and its decay is 0.3 a season, both at their lower
bounds. That is a fast-moving, barely shrunk value that forgets 70% at each
rollover.

The `team` diagnostic has one value per team, with no venue at all. It
gets a *lower* 2000-2016 log loss (0.56919) than any venue version. It also
lowers the base learning rate `k` from 0.0995 to 0.057 and puts `vpv_w`
on its bound at 1.

So the gain is a second, faster rating timescale (recent over- or
under-performance against the rating), not a venue effect. The
`home_away` split (0.56951) is worse than per-state.

This is the main finding of the experiment. The backbone wants a
two-timescale rating, and per-state VPVs were picking part of that up.

### 5.3 The known biases are barely touched

Home-margin bias by home team (mean predicted − actual, points), 2017-2026:

| home team | games | combined | vpv_state | vpv_home_away ⚑ | vpv_mae ⚑ | p1b_final | 2000-16 combined | 2000-16 p1b_final |
|---|---|---|---|---|---|---|---|---|
| West Coast | 114 | 8.06 | 7.46 | 7.45 | 6.87 | 7.39 | −0.46 | −0.41 |
| Fremantle | 116 | 7.53 | 6.56 | 6.70 | 6.54 | 6.56 | 2.06 | 1.77 |
| Carlton | 109 | 6.01 | 5.93 | 5.47 | 5.56 | 5.89 | 6.11 | 5.88 |
| St Kilda | 110 | 5.58 | 5.32 | 5.06 | 5.19 | 5.35 | −3.01 | −3.04 |
| Sydney | 117 | 0.75 | 0.19 | −0.09 | −0.12 | 0.10 | −2.62 | −2.58 |
| Geelong | 124 | −6.30 | −6.48 | −6.63 | −6.40 | −6.60 | −6.03 | −5.78 |
| *all games* | 2063 | **+2.49** | +2.24 | – | +2.04 | **+2.23** | +0.19 | +0.16 |
| *team bias RMS* | | 3.31 | 3.20 | – | 3.12 | 3.21 | 3.22 | 3.11 |

| ground | games | combined | p1b_final |
|---|---|---|---|
| West Coast at Perth Stadium | 98 | 10.52 | 9.81 |
| Fremantle at Perth Stadium | 98 | 7.35 | 6.32 |
| Geelong at Kardinia Park | 84 | −5.08 | −5.38 |

Full tables, with every run: [`phase1b-results.md`](phase1b-results.md#home-margin-bias-by-home-team-2017-2026-held-out-mean-predicted---actual-margin-points).

Why VPVs can't fix these biases:

- **WA is not a stable venue effect.** In 2000-2016 West Coast at home was unbiased (−0.5) and Fremantle only +2.1. The held-out WA bias sits mostly in 2022-2025. Fremantle is *over*-predicted at home (+7.5) and *under*-predicted away (about −8). So the model's travel/home edge for WA teams is too big now, which is a league-level shift.
- **Most teams show home − away bias of about +5 held out.** The overall home bias went from +0.2 (2000-2016) to +2.2 (2012-2016) and +2.5 (held out). Home advantage has declined, and a static `hga` tuned on 2000-2016 overstates it. The season-to-season autocorrelation of a team's home bias is about 0.03, so a per-team learned value has nothing stable to learn. The fix is a time-varying league home advantage, not per-team values.
- **Carlton (+6) and Geelong (−6) are persistent in both windows.** Geelong at Kardinia Park outperforms its rating, and Carlton underperforms at home. A per-team VPV should catch this. It doesn't, I think because the VPV is learned from *shot* residuals while much of the bias is in *points* (conversion), and a small, steady per-team signal is swamped by game-to-game noise at the shrinkage log loss picks. `vpv_mae` ⚑ (tuned on MAE) has a heavier, slower value (w 0.68, n0 60, decay 0.73). It moves the biases most (WCE at Perth Stadium 9.2, overall +2.0) and has the best held-out numbers of any run. But it has the *worst* 2000-2016 log loss (0.57000), so it can't be chosen under the rules.

## 6. Totals

| | 2000-16 score RMSE | held score RMSE | held total bias | recent total bias |
|---|---|---|---|---|
| combined | 24.535 | 21.975 | +2.27 | −1.49 |
| totals | 24.400 | 21.757 | −0.30 | −1.31 |
| p1b_final | 24.379 | 21.728 | −0.29 | −1.30 |

- `mu_alpha` rises about 22-fold (0.0014 to 0.032): `mu` now follows the season's scoring level within a few rounds.
- The season reset of about 0.3 toward last season's mean helps a little.
- League conversion `conv_alpha` drops (0.005 to 0.0009), so conversion is almost a constant.
- Log loss is unchanged (−0.4 bits [−1.4, +0.6]), as expected.
- CRPS of the total drops from 16.18 to 15.78 held out.

What's left is seasonal, by month (2012-2026, predicted − actual):

| month | March | April | May | June | July | August | September |
|---|---|---|---|---|---|---|---|
| p1b_final | −5.2 | −0.5 | +2.2 | +3.1 | +0.7 | −4.4 | +1.2 |

Scoring is high in March (`mu` is still at last season's level), drops
through winter and comes back in August. `mu` lags this. A within-season
scoring term (round or month effect, or weather) is the next totals
experiment.

## 7. Distribution width, coverage and PIT

### 7.1 Fat tails: not needed

Tuned on log loss, both mixtures go to `tail_shape` 60 (normal).

Tuned on score log density, gamma and invgamma settle at shape about 35
(excess kurtosis about 3/35 ≈ 0.09 on the latent scale, less after conversion), with mean log density 9.21292 against 9.21303
for the plain normal. That is less than the 0.001 adoption threshold, so
`choose_dist()` keeps the normal copula.

The t copula with df 4 or 10 (`tcop_*`) is indistinguishable from the
normal on every score:

- Held-out CRPS margin is 18.747 / 18.748 against 18.750.
- The kernel log score is within 0.001.
- 95% coverage is 0.960 / 0.958 against 0.959.

AFL scores are already a sum of a negative-binomial shot count and binomial
conversion, and that gives enough tail.

### 7.2 How wide

Two width settings tuned on 2000-2016 disagree:

- Log loss wants `var_scale` 0.84, which is too narrow: 95% margin coverage is 0.931 in 2000-2016.
- Score log density wants 1.09-1.10, which is well calibrated in 2000-2016: 0.510 / 0.808 / 0.954.

Why: the OLS slope of actual on predicted margin is 1.07 (SE 0.03) in
2000-2016. Predicted margins are too *timid*. A narrower distribution
makes the probabilities more extreme, which partly makes up for the
timid means, and log loss rewards that.

Coverage of simulated scores, 2017-2026 held out:

| run | var_scale | margin 50 / 80 / 95 | total 50 / 80 / 95 | sim vs actual margin SD | sim vs actual total SD | draws sim / actual |
|---|---|---|---|---|---|---|
| combined | 0.838 | 0.517 / 0.784 / 0.941 | 0.483 / 0.783 / 0.941 | 32.2 / 33.4 | 27.3 / 28.5 | 1.0% / 0.9% |
| var1 | 1 | 0.531 / 0.796 / 0.950 | 0.495 / 0.794 / 0.947 | 33.3 / 33.4 | 28.1 / 28.5 | 1.0% / 0.9% |
| p1b_final | 0.842 | 0.523 / 0.788 / 0.942 | 0.482 / 0.783 / 0.940 | 32.4 / 33.3 | 26.6 / 27.9 | 1.0% / 0.9% |
| **p1b_sims** | 1.095 | 0.546 / 0.808 / 0.958 | 0.507 / 0.804 / 0.953 | 34.5 / 33.3 | 28.0 / 27.9 | 1.0% / 0.9% |

PIT deciles, 2012-2026 (each should be 0.10): the lowest home-score decile
improves from 0.145 (combined) to 0.124 (p1b_final). That is the totals fix:
fewer actual scores now land in the bottom tenth of the predicted
distribution.
The remaining deciles are within 0.08-0.11. Margin PIT tails (outside the
central 90%) are:

- p1b_final: 0.122.
- p1b_sims: 0.099.
- Target: 0.10.

Held-out calibration of Phase 1b final (favourite's probability bins) is
within ±0.023 in every bin. That is the same as combined (±0.016) and v1
(±0.028).

Held out, `p1b_sims` is about 3% too wide on the margin (34.5 against 33.3)
and right on the total. `var1` hits the held-out margin SD almost exactly.
But choosing 1.0 over 1.095 would mean choosing on test seasons, so I have
not. The scoring got more predictable after 2017 (held-out margin RMSE 33.3
against 36.6 in 2012-16), and a width fixed on 2000-2016 can't know that.

### 7.3 Stretch (⚑ post hoc)

The timid means suggest stretching the predicted margin, keeping the total,
and then using an honest width. `p1b_coherent` alternates two steps:

- It tunes `stretch` on log loss.
- It tunes `var_scale` on score log density.

The result is stretch 1.117 and var 1.095. On 2000-2016 it matches p1b_final's log loss (0.56931 against 0.56930) with well-calibrated intervals.

Held out it is worse on MAE: +0.134 [+0.037, +0.229] against combined.
The held-out slope is 1.03, so the means are no longer timid after 2017.
Its home bias also rises to +3.15. I wrote the adoption rule ("replace
p1b_final if within 0.0001 of its log loss") before the harness run, and by
that rule it would be adopted. But I added the config after seeing a
diagnostic that printed the held-out slope, so I am **not** adopting it
(§9).

## 8. Residual ML layer on the new backbone

I used the same recipe as Phase 1: features plus backbone prediction, then
xgboost or glmnet on the backbone's margin residual. Tuning used season CV
within 2000-2016 (splits 2009-2016).

| layer − backbone | view | Δ bits [90%] | Δ MAE [90%] |
|---|---|---|---|
| xgboost − p1b_final | 2017-2026 | +2.3 [−3.1, +7.8] | −0.036 [−0.124, +0.051] |
| | 2021-2026 | +3.1 [−0.9, +7.1] | −0.088 [−0.195, +0.016] |
| | 2012-2026 | −3.9 [−11.0, +3.4] | −0.001 |
| glmnet − p1b_final | 2017-2026 | +1.6 [−1.8, +5.1] | −0.018 |
| | 2021-2026 | +1.1 [−1.6, +3.8] | −0.028 |
| | 2012-2026 | −1.5 [−6.8, +3.8] | −0.006 |
| xgboost / glmnet − p1b_coherent ⚑ | 2017-2026 | +2.2 / +2.6 | −0.116 / −0.116 (sig.) |

On p1b_final, xgboost gives held out 326.9 bits / 26.14 MAE and recent
216.9 / 25.90. That is the best recent number of any run. It also halves
the held-out home bias (2.23 to 1.06), because it learns the drift in home
advantage. But it loses on 2012-2016, and none of the intervals exclude
zero. This is the same picture as Phase 1: worth keeping as the place for
lineup features, not worth adopting alone.

On p1b_coherent the layer's MAE gain is significant. It mostly undoes the
stretch, so it does not support the stretch.

## 9. Configs added after seeing held-out results

I ran these after the first held-out tables or diagnostics. None was used
to choose the recommended backbone.

| config | what I had seen | status |
|---|---|---|
| `vpv_mae` | held-out bias tables showing VPVs didn't move WA/Geelong | sensitivity only; worse 2000-16 log loss |
| `vpv_team` | `vpv_state`'s tuned n0/decay at bounds | diagnostic (§5.2) |
| `vpv_home_away` | held-out home-vs-away bias split | worse than `vpv_state` on 2000-16 |
| `p1b_coherent` (stretch) | a diagnostic that printed the 2000-16 *and* held-out slope | not adopted, despite its pre-written rule |

The ML runs on p1b_coherent (`1bc_*`) inherit its flag.

## 10. Recommendation

**Backbone for Phase 2 (Layer B lineups): `p1b_final`.**

That is Phase 1 combined plus:

- per-state VPV (w 0.129, n0 0.5, decay 0.3);
- totals retuned on score RMSE (mu_alpha 0.032, mu_reset 0.32, conv_alpha 0.0009);
- `var_scale` 0.842 for probabilities and tips.

It is chosen by the rules on 2000-2016. The gain over combined in bits and
MAE is small and not significant. But it has the same sign held out and
recent, and it fixes the totals (score RMSE −0.25, total bias +2.3 to −0.3),
which Phase 3 sims need. The per-state VPV should be read as a stand-in
for a "form" term (§5.2), and is likely to be replaced by one.

**For Phase 3 (season sims): `p1b_final` means with `var_scale` 1.095
(`p1b_sims`) and the plain Gaussian copula.**

- It is the width tuned on the score distribution.
- It is calibrated in 2000-2016, and about 3% wide on the margin held out. For ladder and finals odds, slightly too wide is the safer error.
- Fat tails (gamma, inverse gamma, t copula) add nothing.
- Simulated draw rate is 1.0% against 0.9% actual.

Keep the two widths separate, one for probabilities (0.84) and one for sims
(1.095), until the location fix below lands. Then re-check whether one width
does both.

**Not adopted:**

- per-ground VPVs (weight tunes to 0);
- fat-tailed mixtures and the t copula;
- the margin stretch (§7.3, flagged);
- the residual ML layer on its own.

**Next Layer A experiments**, cheap and before or alongside Layer B:

1. **Two-timescale ratings**: a slow team rating plus a fast "form" component, each with its own learning rate. Replace `vpv_state` with it.
2. **Time-varying league home advantage**: `hga` learned walk-forward, like `mu`. This targets the +2.2 held-out home bias, which is most of what the VPVs were asked to fix.
3. **Within-season scoring term** for the March and August total bias.
4. **Walk-forward width**: `var_scale` re-estimated each season on the trailing seasons' score log density, so Phase 3 widths can follow the 2017+ fall in spread without choosing on test seasons.

## 11. Proposed Layer B (lineups) experiment

**Goal:** adjust each game's expected shots for who is actually playing,
relative to who the team ratings assume.

**Data.** Use the cached AFL player stats for 2012-2026 (Player Ratings
points, time on ground, team, round). There is no betting data, as
settled in research-and-plan §5.

**Player value.** Each player gets a recency-weighted average of rating
points per game (exponential decay over games), shrunk toward a position
or replacement mean by games played. Debutants get the replacement value.
It is computed walk-forward, using only games before the round.

**Lineup delta.** For game g and team t:

`L = Σ value(named 22) − Σ value(typical 22)`

The "typical 22" is the team's time-on-ground-weighted lineup over its
last N games, the lineup the Layer A rating was earned with. L = 0 means
Layer A is trusted as is.

**Adjustment, two versions:**

- (B1) a single coefficient: `V += β · (L_home − L_away)` in shots, tuned with the backbone on walk-forward log loss;
- (B2) the tidymodels residual layer with lineup features: L, top-5 value change, key-position, ruck and midfield splits, and the number of changes.

**Fallback levels**, the layered fallback from §5 of the plan, evaluated
separately:

- (i) the actual named lineup;
- (ii) the expected lineup (last week's 22 with known outs), which is what is available before team selection;
- (iii) none (Layer A only).

The model must never be worse than (iii) when lineups are missing.

**Windows.** 2012 is burn-in for player values. Tune on 2013-2016 and
report 2017-2026 held out, 2021-2026 recent, and by season. The tuning
window is short, so tune β and at most two or three hyper-parameters. The
B2 layer uses season CV within 2013-2016.

**Comparisons.** Bootstrap by round against `p1b_final` and against v1,
with the same tables as here, plus:

- results by size of |L_home − L_away|, which is where lineups should matter;
- Round 1 and early rounds, where the switch happens.

**Order.** Run the two-timescale rating first, or alongside: a form term
and lineup changes overlap, since a team's dip after injuries looks like
"form". Layer B should be judged on top of the backbone it will ship with.

## 12. Reproduce

```bash
scripts/model_v2/setup/install_r.sh                       # if tidymodels/xgboost missing
# tuning (2000-2016), in order
Rscript scripts/model_v2/eval/tune_shots.R vpv_venue vpv_state vpv_venue_state totals \
  tails_gamma tails_invgamma dist_normal dist_gamma dist_invgamma
Rscript scripts/model_v2/eval/tune_shots.R p1b_totals p1b_final p1b_sims
Rscript scripts/model_v2/eval/tune_shots.R vpv_mae vpv_team vpv_home_away p1b_coherent   # flagged extras
# harness runs (one per config) and ML layers
Rscript scripts/model_v2/eval/run_shots_backtest.R var1 vpv_venue vpv_state vpv_venue_state \
  totals dist_normal dist_gamma tcop_4 tcop_10 p1b_final p1b_sims
Rscript scripts/model_v2/eval/run_shots_backtest.R vpv_mae vpv_team vpv_home_away p1b_coherent
Rscript scripts/model_v2/eval/run_shots_backtest.R ml_tune_1b xgboost_1b glmnet_1b
Rscript scripts/model_v2/eval/run_shots_backtest.R ml_tune_1bc xgboost_1bc glmnet_1bc
Rscript scripts/model_v2/eval/run_shots_backtest.R report_1b   # writes phase1b-results.md
Rscript tests/model_v2/run_tests.R
```

Outputs:

- Tuned parameters: `data_files/model_v2/tuning/shots_<config>.json`.
- Per-game backtests: `data_files/model_v2/backtests/shots_<run>.parquet`, with the sample summaries in `shots_<run>_dist.parquet`.

Phase 1 is unchanged. Every Phase 1b switch defaults to off, and
`shots_combined.parquet` re-runs bit-identical (checked by a test).
