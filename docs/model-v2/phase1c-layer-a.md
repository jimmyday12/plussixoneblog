# Phase 1c: Layer A backbone (form, home advantage, rest, totals, width)

Phase 1c tests five changes to the shots-ratings backbone (`p1b_final`) before
the lineups work (Layer B). Each change was tried alone, then together in a
combined final. Generated tables are in `phase1c-results.md`; this document
summarises them and gives a recommendation.

**Headline.** By the pre-written rules, four of the five changes were adopted
on 2000-2016 and combined into `p1c_final`. On the held-out seasons,
`p1c_final` does not beat `p1b_final`:

| | 2017-2026 bits | 2017-2026 MAE | 2021-2026 bits | 2021-2026 MAE | score RMSE (2017-26) |
|---|---|---|---|---|---|
| `p1b_final` | 324.6 | 26.18 | 213.8 | 25.99 | 21.73 |
| `p1c_final` | 322.9 | 26.18 | 211.3 | 25.99 | 21.69 |
| difference [90% interval] | −1.7 [−7.6, +4.0] | −0.002 [−0.08, +0.08] | −2.5 [−7.2, +2.2] | +0.003 | −0.04 |

Each component behaves differently:

- The **totals month profile** fixes the March and August total biases and lowers score RMSE.
- The **rest term** finds one real effect: a short break straight after an interstate trip.
- **Walk-forward width** works, but makes almost no difference.
- **Time-varying home advantage** tuned to zero.
- The **fast "form" component** improved 2000-2016 log loss by about 3 bits over 17 seasons, but it costs 2 to 4 bits held out. It accounts for nearly all of the shortfall: `p1c_final` without form scores 324.1 / 26.17.

Against v1 (preseason fix), `p1c_final` is +46.8 bits [23.1, 71.2] and −0.68 MAE
[−1.02, −0.32] held out, and +19.7 bits [1.4, 38.7] / −0.65 MAE recent.
`p1b_final` against v1 is +48.4 and +22.3.

## 1. Method

All five changes are switches in `shots_ratings.R`, and all default to off.
With the switches off, Phase 1 combined and `p1b_final` reproduce exactly:
`tests/model_v2/test-phase1c.R` checks stored per-game rows, and checks that the
fast path's tuned log loss, RMSE and log density match the JSON.

1. **Two-timescale ratings** (`fast = "attdef" | "margin"`). A second, fast set of attack and defence ratings (or a fast margin rating) is added to the slow ones. After each game:
   - the fast rating is updated with learning rate `fast_k` from the same residual as the slow ratings;
   - it is multiplied by `fast_decay`, so it forgets within a few games;
   - it is re-centred over active teams;
   - it is carried into the next season at `fast_carry`.

   It was tuned twice: replacing `vpv_state` (`form`, `form_margin`) and alongside it (`form_vpv`).
2. **Time-varying league home advantage.** Two variants:
   - `hga_alpha` / `hga_reset`: an additive drift learned walk-forward like `mu`. The season reset is toward last season's observed home edge.
   - `hga_scale_alpha` / `hga_scale_reset`: a learned multiplier on the whole venue term, by least mean squares, with a season reset toward last season's least-squares fit.
3. **Days' break and fatigue.** `sr_schedule_features()` builds per team-game features from the fixture only:
   - break in days, and in hours from `start_utc` (kick-off times are cached for every game since 2000);
   - team byes (gaps in home-and-away rounds);
   - short breaks (≤ 6 days) in the last three games;
   - short break straight after an interstate game.

   The 2020 restart, season openers and breaks over 30 days are NA. Model terms, all home − away in shots on the venue term:
   - `b_short` (break < `short_hours`);
   - `b_bye`;
   - `b_cum` (Δ short breaks in the last three, clamped ±2);
   - `b_short_travel`.

   These sit on top of the existing linear `b_rest`.
4. **Within-season scoring term** (`mu_season = "month"`). A month profile `mu_m3..mu_m9`, in shots, with June = 0, sits on top of the league mean `mu`. `mu` now learns on the deseasonalised value, so the profile is not absorbed into the drift.
5. **Walk-forward width** (`width_wf = L`). At each season start, `var_scale` is re-fitted on the trailing L completed seasons' score log density (`sr_width_fit()`, `optimize` on [0.5, 2]).

**Windows.** Tuning is walk-forward over 2000-2016 only. The report covers:
- 2017-2026 held out;
- 2021-2026 recent;
- 2012-2026 by season.

The rest descriptive analysis (`eval/rest_analysis.R`) uses 2000-2016 only.

**Selection rules.** These were written in `tune_shots.R` before any harness run. `ADOPT_LL = 1e-4` is 2000-2016 mean log loss, about 0.45 bits over 17 seasons.

| rule | candidate | 2000-2016 result | adopted |
|---|---|---|---|
| 1 form | better of `form` / `form_margin`, or `form_vpv` | 0.56819 vs 0.56930 | yes (`attdef` mode) |
| 1b form vs VPV | keep `vpv_state` if `form_vpv` beats the best form by `ADOPT_LL` | 0.56819 vs 0.56859 | yes, keep both |
| 2 home advantage | better of `hga_drift` / `hga_scale` | 0.56930 vs 0.56930 (both tuned to 0) | no |
| 3 rest | best of the five rest variants | `rest_all` 0.56885 vs 0.56930 | yes |
| 4 totals | `totals_month`, score RMSE must fall by 0.01 | 24.360 vs 24.379 | yes |
| 5 width | L in {3, 5, 10}, by score log density | L = 10: 9.19861 vs fixed 1.095: 9.19863 | yes |

The adopted parts were tuned together in a chain:

1. `p1c_loc`: log loss, with all location, form and rest parameters free.
2. `p1c_totals`: score RMSE, with the month profile, `mu_alpha`, `mu_reset` and `conv_alpha`.
3. `p1c_final`: log loss, location again.
4. `p1c_sims`: score log density, `var_scale`.

`p1c_sims_wf` is `p1c_sims` with the walk-forward width (L = 10).

Every harness run uses the unchanged harness (`walk_forward`, `scorecard`,
`squiggle_reference`, 4,000 samples a game). Bootstraps resample per-game
differences by round (B = 5,000), and intervals are 90%.

## 2. Tuned parameters (2000-2016)

Selected parameters (all are in `phase1c-results.md`, "Tuned parameters").

| param | `p1b_final` | `form` | `rest_all` | `totals_month` | `p1c_final` |
|---|---|---|---|---|---|
| k (slow) | 0.0946 | 0.0880 | 0.0946 | 0.0946 | 0.0845 |
| carry | 0.608 | 0.639 | 0.608 | 0.608 | 0.651 |
| fast_k | 0 | 0.051 | 0 | 0 | 0.049 |
| fast_decay | 1 | 0.478 | 1 | 1 | 0.497 |
| fast_carry | 0 | 0.276 | 0 | 0 | 0.377 |
| vpv_w | 0.129 | (none) | 0.129 | 0.129 | 0.112 |
| hga (shots) | 0.473 | 0.495 | 0.473 | 0.473 | 0.518 |
| b_rest (shots/day) | −0.083 | −0.082 | −0.110 | −0.083 | −0.109 |
| b_short | 0 | 0 | 0.047 | 0 | 0.013 |
| b_bye | 0 | 0 | −0.101 | 0 | −0.154 |
| b_cum | 0 | 0 | 0.063 | 0 | 0.069 |
| b_short_travel | 0 | 0 | −0.908 | 0 | −0.905 |
| mu_m3 / m4 / m5 / m7 / m8 / m9 (shots) | 0 | 0 | 0 | 1.26 / 0.38 / 0.35 / −0.01 / 0.45 / 0.26 | 1.25 / 0.37 / 0.34 / −0.02 / 0.44 / 0.30 |
| var_scale (sims) | 1.095 (`p1b_sims`) | | | | 1.093 (`p1c_sims`) |

Notes:

- **Form.** `fast_decay` near 0.5 means the form component has a half-life of about one game. With `fast_k` about 0.05 against a slow `k` of 0.085, it is a short-memory overlay.
- **Home advantage.** `hga_alpha`, `hga_reset`, `hga_scale_alpha` and `hga_scale_reset` all tuned to exactly 0.
- **Single rest terms.** `rest_short`, `rest_bye` and `rest_cum` tuned alone stopped near 0 after 12 evaluations. A grid confirmed the minima are flat: `b_bye = −0.2` is 7e-6 better, which is negligible.

## 3. Scorecard

### 3.1 Held out and recent

Bits are totals (higher is better); MAE is the mean absolute margin error.

| model | 2017-26 bits | 2017-26 MAE | 2017-26 score RMSE | 2021-26 bits | 2021-26 MAE |
|---|---|---|---|---|---|
| `p1c_final` | 322.9 | 26.177 | 21.688 | 211.3 | 25.988 |
| `p1c_sims_wf` | 323.1 | 26.169 | 21.688 | 210.9 | 25.994 |
| `p1b_final` | 324.6 | 26.179 | 21.728 | 213.8 | 25.985 |
| Phase 1 combined | 322.4 | 26.214 | 21.975 | 211.6 | 26.046 |
| v1 (preseason fix) | 276.2 | 26.85 | | 191.5 | 26.64 |
| Squiggle Punters | 342.2 | 25.56 | | 229.2 | |
| Squiggle Aggregate | 321.9 | 26.12 | | 219.4 | 25.76 |
| Squiggle top model, 2017-26 (MoS) | 324.2 | 26.26 | | 223.2 | |

The Squiggle lines use Squiggle's own game counts. Further references are in `phase1c-results.md`, "Squiggle reference lines".

Over 2012-2026, `p1c_final` scores 547.5 bits and 27.11 MAE. Against `p1b_final` that is +1.4 bits [−5.6, +8.3] and −0.056 MAE [−0.123, +0.010]. The 2012-2016 part of that window is in the tuning set.

### 3.2 Bootstraps

Differences in total bits and mean MAE, resampled by round.

| comparison | view | Δ bits [90%] | Δ MAE [90%] |
|---|---|---|---|
| `p1c_final` − `p1b_final` | 2017-26 | −1.7 [−7.6, +4.0] | −0.002 [−0.079, +0.078] |
| | 2021-26 | −2.5 [−7.2, +2.2] | +0.003 [−0.101, +0.106] |
| `p1c_final` − v1 | 2017-26 | +46.8 [23.1, 71.2] | −0.675 [−1.020, −0.322] |
| | 2021-26 | +19.7 [1.4, 38.7] | −0.647 [−1.096, −0.222] |
| `p1b_final` − v1 | 2017-26 | +48.4 [25.1, 72.3] | −0.673 [−1.013, −0.325] |
| | 2021-26 | +22.3 [4.5, 40.6] | −0.650 [−1.082, −0.242] |
| `rest_all` − `p1b_final` | 2017-26 | +0.2 [−3.3, +3.8] | −0.048 [−0.098, +0.001] |
| | 2012-26 | +2.5 [−1.9, +6.9] | −0.051 [−0.093, −0.008] |
| `p1c_no_form` − `p1b_final` ⚑ | 2017-26 | −0.5 [−4.7, +3.7] | −0.015 [−0.076, +0.045] |

⚑ marks an ablation, not a candidate (see §10).

### 3.3 By season

`p1c_final` beats `p1b_final` in 2019, 2020, 2023, 2024 and 2026. It loses in 2017, 2018, 2021, 2022 and 2025. The largest loss is 2021, at −2.2 bits. The by-season table, with v1, combined and the Squiggle Aggregate, Punters and best model each year, is in `phase1c-results.md`, "By season".

## 4. Ablations

Each row is its own tuned config and harness run. Differences are against `p1b_final`.

| run | 2000-16 log loss | 2017-26 bits | Δ bits [90%] | Δ MAE [90%] | 2017-26 score RMSE | 2021-26 Δ bits |
|---|---|---|---|---|---|---|
| `p1b_final` | 0.56904 | 324.6 | | | 21.728 | |
| `form` | 0.56836 | 321.3 | −3.3 [−9.5, +2.7] | +0.045 [−0.05, +0.14] | 21.763 | −3.6 |
| `form_margin` | 0.56840 | 321.0 | −3.6 [−9.9, +2.5] | +0.048 | 21.752 | −3.8 |
| `form_vpv` | 0.56798 | 323.9 | −0.7 [−5.6, +4.0] | −0.005 | 21.732 | −0.9 |
| `hga_drift` | 0.56904 | 324.7 | +0.1 | +0.004 | 21.727 | +0.1 |
| `hga_scale` | 0.56906 | 324.7 | +0.1 | −0.002 | 21.727 | +0.0 |
| `hga_reset_diag` ⚑ | 0.57037 | 324.2 | −0.4 [−6.5, +5.6] | −0.016 | 21.710 | −1.3 |
| `rest_short` / `rest_bye` / `rest_cum` | 0.56904 | 324.6 | 0.0 | 0.000 | 21.728 | 0.0 |
| `rest_travel` | 0.56861 | 325.5 | +0.9 [−2.7, +4.4] | −0.038 [−0.088, +0.010] | 21.713 | −0.1 |
| `rest_all` | 0.56861 | 324.8 | +0.2 [−3.3, +3.8] | −0.048 [−0.098, +0.001] | 21.715 | −0.6 |
| `totals_month` | 0.56906 | 324.5 | −0.1 [−0.7, +0.4] | +0.007 | **21.683** | +0.0 |
| `width_3` / `width_5` / `width_10` | 0.5699-0.5700 | 324.3-324.4 | −0.3 to −0.2 | ≈0 | 21.728 | −1.3 to −0.9 |
| `p1c_final` | 0.56758 | 322.9 | −1.7 [−7.6, +4.0] | −0.002 [−0.08, +0.08] | 21.688 | −2.5 |
| `p1c_sims` | 0.56851 | 322.7 | −1.9 | −0.013 | 21.688 | −3.2 |
| `p1c_sims_wf` | 0.56852 | 323.1 | −1.5 | −0.010 | 21.688 | −2.9 |
| `p1c_no_form` (`fast = none`) | 0.56884 | 324.1 | −0.5 [−4.7, +3.7] | −0.015 | **21.667** | −0.7 |
| `p1c_no_rest` | 0.56802 | 322.2 | −2.4 [−7.2, +2.1] | +0.025 | 21.704 | −2.2 |
| `p1c_no_month` (`mu_season = none`) | 0.56753 | 322.9 | −1.7 | −0.008 | 21.731 | −2.7 |

Notes on reading the table:

- The 2000-16 log loss here comes from the harness (sampled). It differs slightly from the fast-path tuning values in §1.
- The width runs and `p1c_sims` show higher 2000-16 log loss because they use the wider sampling `var_scale`.
- The ablations remove one part from `p1c_final` with the other parameters held fixed, so they are not re-tuned.

What the ablations say:

- **Form** is the only part with a consistent held-out cost. It loses about 3 bits alone and about 1.2 bits inside the final; compare `p1c_final` with `p1c_no_form`.
- **Rest** is worth about +0.7 bits and −0.03 MAE inside the final (`p1c_final` against `p1c_no_rest`). It is also the part that keeps the final's MAE level with `p1b_final`.
- **Month profile** is the only part that moves score RMSE: 21.731 without it, 21.688 with it.

## 5. Home advantage

Learning the league home advantage walk-forward does not help on 2000-2016. Both the additive drift and the multiplier tuned to zero.

Season-level home bias swings by ±5 points from year to year, so a learning rate that tracks it chases noise. A diagnostic grid on 2000-2016 showed this directly: forcing a season reset removes the 2012-2016 home bias (2.04 → 0.4 points) but raises log loss and MAE.

To show what forcing it would do on held-out seasons, `hga_reset_diag` (⚑) runs `p1b_final` with `hga_reset = 0.7` and nothing re-tuned. It was added after `hga_drift` tuned to zero, and before any held-out run of the Phase 1c configs.

Overall home-margin bias, mean predicted − actual (points):

| view | `p1b_final` | `hga_drift` | `hga_scale` | `hga_reset_diag` ⚑ | `p1c_final` |
|---|---|---|---|---|---|
| 2000-2016 | 0.16 | 0.16 | 0.15 | | 0.07 |
| 2012-2016 | 2.02 | 2.01 | 2.01 | | 1.94 |
| 2017-2026 | 2.23 | 2.22 | 2.22 | 0.19 | 2.34 |
| 2021-2026 | 2.31 | 2.30 | 2.29 | | 2.35 |

The 2017-2026 target was +2.2. `hga_reset_diag` removes it league-wide (2.23 → 0.19), but it costs 0.4 bits and its tuning log loss is worse (0.57037). Every team shifts by about 2 points, so a team-specific bias is not fixed; the list's ordering is unchanged.

Bias at the known grounds, 2017-2026 held out (points; positive = home team over-rated):

| group | games | `p1b_final` | `hga_drift` | `hga_reset_diag` ⚑ | `form` | `p1c_final` |
|---|---|---|---|---|---|---|
| West Coast at Perth Stadium | 98 | 9.81 | 9.78 | 7.88 | 10.99 | 10.31 |
| Fremantle at Perth Stadium | 98 | 6.32 | 6.30 | 4.30 | 7.04 | 6.22 |
| Geelong at Kardinia Park | 84 | −5.38 | −5.43 | −7.42 | −5.07 | −5.29 |
| Carlton (all home games) | 109 | 5.89 | 5.88 | 3.70 | 6.17 | 6.21 |
| Fremantle away | 110 | 7.20 | 7.19 | 5.20 | 8.25 | 7.6 |
| West Coast away | 113 | −1.67 | −1.68 | −3.54 | −0.98 | −1.4 |

The full bias-by-home-team table, for 2017-2026 and for 2000-2016, is in `phase1c-results.md`, along with home bias by season and the learned `hadj` / `hscale` path.

The remaining bias is team- and ground-specific, not league-wide:
- WA teams at Perth Stadium are over-rated by 6 to 10 points.
- Geelong at Kardinia Park is under-rated by 5 points.
- Carlton at home is over-rated by 6 points.

A league-wide term cannot fix these without moving every other team. The form component makes the WA bias slightly worse: West Coast at Perth Stadium goes from 9.8 to 11.0.

## 6. Totals: bias by month

Predicted − actual total (points). February is counted as March and October as September.

| month | games (2017-26) | `p1b_final` 2017-26 | `p1c_final` 2017-26 | `p1b_final` 2012-26 | `p1c_final` 2012-26 |
|---|---|---|---|---|---|
| Mar | 193 | −5.58 | −0.08 | −5.15 | 0.59 |
| Apr | 345 | −1.42 | −3.38 | −0.46 | −1.99 |
| May | 347 | 2.84 | 2.07 | 2.23 | 1.65 |
| Jun | 302 | 3.37 | 1.46 | 3.09 | 1.37 |
| Jul | 397 | 0.23 | −0.55 | 0.66 | −0.04 |
| Aug | 361 | −3.86 | −1.68 | −4.44 | −2.32 |
| Sep | 118 | 2.24 | 2.07 | 0.98 | 0.73 |

The month profile removes the March under-prediction (−5.6 → −0.1 held out) and halves the August one (−3.9 → −1.7). It costs about 2 points in April.

The fitted profile in shots is:

| Mar | Apr | May | Jun | Jul | Aug | Sep |
|---|---|---|---|---|---|---|
| +1.25 | +0.37 | +0.34 | 0 | −0.02 | +0.44 | +0.30 |

That is about +4.5 points per team in March relative to June. It is not monotone: August scoring is higher than mid-winter.

Held-out score RMSE falls from 21.728 to 21.683 alone, and to 21.688 in the final. The tuning-window, by-season and month-profile tables are in `phase1c-results.md`.

## 7. Rest and fatigue

### 7.1 Descriptive, 2000-2016 only

The residual is the team's actual − predicted margin under `p1b_final`, with its linear rest term switched off. Intervals come from a round-block bootstrap.

| condition | team-games | mean residual | 90% interval |
|---|---|---|---|
| own break ≤ 5 days | 32 | −1.2 | [−9.2, +5.7] |
| 6 days | 1836 | −0.3 | [−1.4, +0.8] |
| 7 days | 2389 | +0.4 | [−0.6, +1.4] |
| 8-9 days | 1558 | +0.1 | [−1.1, +1.3] |
| 10-13 days | 210 | −0.8 | [−3.7, +2.1] |
| 14+ days | 224 | −1.3 | [−4.3, +1.8] |
| 132-144 hours | 469 | −2.9 | [−5.8, −0.04] |
| break 3+ days shorter than opponent | 211 | +1.5 | [−2.3, +5.4] |
| short breaks in last 3: opponent minus team = 2 | 146 | +4.7 | [0.2, 9.9] |
| short break, previous game interstate | 620 | −2.2 | [−4.6, +0.3] |
| short break, previous game in home state | 1248 | +0.7 | [−1.0, +2.1] |
| after a team bye | 123 | −2.6 | [−7.5, +2.4] |

Regression on home − away differences, with round-block bootstrap standard errors:
- linear days: −0.48 points/day [−1.2, +0.1];
- `d_short`: −0.4 [−2.3, +1.6];
- `d_short_travel`: −2.5 [−5.7, +0.6];
- `d_post_bye`: −3.0 to −3.5 [about −8, +1].

**The versions pre-specified from these tables were:**

| version | why |
|---|---|
| `rest_short` | the break in hours, with a threshold at 144 hours (the 132-144h dip) |
| `rest_bye` | the first game after a team bye |
| `rest_cum` | Δ short breaks in the last three games (the ±2 result) |
| `rest_travel` | short break straight after an interstate game |
| `rest_all` | all four, plus the existing linear `b_rest` |

**Start times.** `matches.parquet` holds `start_utc` for every game since 2000, so breaks are counted in hours as well as days. The hour features agree with the day counts, which a test checks.

### 7.2 Results

On 2000-2016, the short-break, bye and cumulative terms tuned alone to essentially zero. Only the short-break-after-travel term survived: −0.9 shots, which is about −3.3 points of margin.

Held-out team residuals under `p1b_final` (which has only the linear rest term) and `p1c_final`:

| condition, 2017-2026 | team-games | `p1b_final` | `p1c_final` |
|---|---|---|---|
| short break after interstate | 526 | −3.17 [−5.35, −0.98] | −1.19 [−3.36, +0.97] |
| break ≤ 5 days | 200 | +1.56 [−1.2, +4.5] | +1.79 [−1.0, +4.8] |
| 6 days | 1046 | −0.07 [−1.5, +1.3] | +0.41 [−1.0, +1.8] |
| 132-144 hours | 299 | −0.82 [−4.0, +2.4] | −0.46 [−3.7, +2.8] |
| after a team bye | 204 | +1.86 [−1.6, +5.4] | +2.24 [−1.2, +5.8] |
| 3 short breaks in the last 3 | 53 | | −2.0 [−10.2, +4.5] |

The `rest_all` run alone brings "short after interstate" to −0.92.

The full held-out tables are in `phase1c-results.md`, "Rest and fatigue: held out". They cover each break bucket, hour bucket and group, with game counts and intervals, and paired bits and MAE differences against `p1b_final` by shorter break and break difference.

**Answer on short breaks.**
- A short break on its own (6 days, or under 144 hours) has no measurable effect, in 2000-2016 or held out.
- Five-day breaks are rare before 2017 (32 team-games) and show no penalty held out.
- A short break straight after an interstate game does cost the team:
  - about 2 points in 2000-2016;
  - about 3 points held out (−3.2 [−5.4, −1.0]);
  - the model term removes most of it.
- The 132-144 hour dip in 2000-2016 did not repeat held out.
- The cumulative short-break effect, and the after-bye effect, are suggestive but too noisy to model. The tuned coefficients for both are small.

The linear `b_rest` grows from −0.08 to −0.11 shots/day in the final. In practice that is a small long-break and post-bye term.

## 8. Calibration, coverage and PIT

**Calibration (2017-2026).** `p1c_final` is about as calibrated as `p1b_final`. In each probability bin the gap between predicted and actual favourite win rate is within ±0.03; the largest is −0.026 in the 0.5-0.6 bin.

**Width (held out).**

| run | var_scale | margin coverage 50 / 80 / 95 | total coverage 50 / 95 | margin PIT tails (should be 0.10) | simulated vs actual margin SD |
|---|---|---|---|---|---|
| `p1b_final` (tuned for log loss) | 0.842 | 0.523 / 0.788 / 0.942 | 0.482 / 0.940 | 0.122 | 32.4 vs 33.3 |
| `p1b_sims` | 1.095 fixed | 0.546 / 0.808 / 0.958 | 0.507 / 0.953 | 0.099 | 34.5 vs 33.3 |
| `width_10` | walk-forward | 0.541 / 0.804 / 0.956 | 0.500 / 0.951 | 0.103 | 34.1 vs 33.3 |
| `p1c_sims` | 1.093 fixed | 0.547 / 0.815 / 0.957 | 0.505 / 0.950 | 0.101 | 34.5 vs 33.3 |
| `p1c_sims_wf` | walk-forward | 0.541 / 0.812 / 0.955 | 0.499 / 0.947 | 0.106 | 34.1 vs 33.3 |

The walk-forward `var_scale` (L = 10) falls from about 1.10 in 2013-2016 to about 1.05 in 2023-2026. Held out, that narrows the simulated spread slightly toward the actual (margin SD 34.5 → 34.1; total SD 27.9 → 27.7, against 27.8 actual). The coverage and log density changes are tiny, under 0.3 bits.

By the rule (2000-2016 log density) the L = 10 window is adopted, but only by 2e-5. It is better for the reason it was designed for, since it does not freeze a 2000-2016 width, rather than for the score.

PIT deciles, CRPS and the by-season `var_scale` path are in `phase1c-results.md`.

## 9. Results by game group

The bits and MAE differences of `p1c_final` against `p1b_final`, by shorter break and by break difference, all have intervals spanning zero. The largest losses are in 7-day and same-break games. Those are the common case, so this is the form component's cost spread evenly, not a rest effect.

## 10. Flags: configs and changes made after seeing results

- **`hga_reset_diag`** is a diagnostic. It was added after `hga_drift` tuned to zero on 2000-2016, and before any held-out run of the Phase 1c configs. It is not a candidate and was not tuned.
- **`p1c_no_form`, `p1c_no_rest`, `p1c_no_month`** were specified before the final run, as ablations. They are not candidates. `p1c_no_form` scoring better held out is not used to choose the backbone (see §11).
- **Rest single-term early stops.** `rest_short`, `rest_bye` and `rest_cum` stopped after 12 L-BFGS-B evaluations near zero. A 2000-2016 grid, run after those tunings and before any held-out run, confirmed the minima are flat. Nothing was re-tuned.
- **Tooling.** An optional parallel gradient (`TUNE_CORES`) was added mid-phase. It computes the same bounded central differences as `optim`, identical to 5e-17, so tuned values do not depend on it.
- **Report fix.** The rules table in `phase1c-results.md` first printed the form-vs-VPV row's "adopted" as its negation. The rule itself, in `choose_form()`, was always applied correctly: `p1c_final` keeps `vpv_state`. Only the report's label was fixed.
- No config was added or re-tuned after seeing 2017-2026 results.

## 11. Recommended backbone for Layer B

**Per the pre-written rules, the Phase 1c backbone is `p1c_final`, with `p1c_sims_wf` for simulations.** The rules were fixed before any held-out run, and this document does not overrule them on test seasons.

The held-out evidence is plain, though:
- `p1c_final` is not better than `p1b_final`. It is −1.7 bits [−7.6, +4.0], and MAE is flat.
- The form component is the reason.
- Rest and the month profile are worth keeping on their own evidence: rest improves MAE and fixes a specific held-out bias; the month profile fixes the March and August totals.

The intervals are wide, so none of this is decisive. The recommendation is:

1. **Ship-ready parts (adopted on 2000-2016, consistent held out):**
   - the short-break-after-travel term and the other rest terms;
   - the month profile;
   - the walk-forward width (L = 10).
2. **Form: undecided, carried into Layer B ⚑.** A two-timescale rating and lineup changes overlap: a team's dip after injuries looks like "form". Layer B tunes on 2013-2016, so it should tune `fast_k`, `fast_decay` and `fast_carry` jointly with the lineup coefficient, with `fast = none` as one of the candidates. If lineups explain the short-term movement, form should tune toward zero there.

   This plan was made after seeing the held-out cost of form, so it is flagged. The choice itself will be made on 2013-2016 by a rule written before the run, not on test seasons.
3. **Stricter adoption threshold.** `ADOPT_LL = 1e-4` (about 0.45 bits over 17 seasons) let in a component worth about 3 tuning bits that did not generalise. For Layer B's shorter four-season window, use a bootstrap rule instead: adopt only if the 2000-2016 (or 2013-2016) round-block bootstrap of per-game log loss gain has a lower 90% bound above 0. Alternatively, raise `ADOPT_LL` to about 5e-4.
4. **Home advantage stays fixed.** The remaining bias is team- and ground-specific (WA at Perth Stadium, Geelong, Carlton). A per-team or per-ground home term with strong shrinkage is a possible later experiment, separate from lineups.

Layer B should report against both `p1b_final` and `p1c_final`, and against v1 and the Squiggle lines, as here.

## 12. Does the Layer B design (phase1b-venue-values.md §11) need to change?

Only in small ways:

- **Backbone.** Judge Layer B on the backbone it ships with: `p1c_final` with form re-tuned jointly (§11 above), not a frozen form component. The "Order" note in §11 already anticipates this; it now has evidence behind it.
- **Typical 22 window and form memory.** The form component's half-life is about one game, and the "typical 22" uses the last N games. If both stay, pick N so the lineup delta is not double-counting the last game or two, for example N ≥ 4. Alternatively, keep the form term out of whichever games L is computed over.
- **Fallback levels.** The rest and travel term uses fixture data only, so it is available at every fallback level, including (iii) none. Nothing changes there.
- **Selection rule.** Use the stricter adoption rule above for B1 and B2.
- **Widths.** Use the walk-forward `var_scale` (`width_wf = 10`) when simulating Layer B, so its interval checks are not tuned on a frozen 2000-2016 width.

The data, the player values, the lineup delta, B1/B2, the fallback evaluation and the windows all stay as written.

## 13. Reproduce

```bash
scripts/model_v2/setup/install_r.sh                 # if tidymodels/xgboost missing
Rscript scripts/model_v2/eval/rest_analysis.R       # descriptive rest tables, 2000-2016
# single-experiment tunings (2000-2016); TUNE_CORES=n parallelises the gradient
Rscript scripts/model_v2/eval/tune_shots.R form form_margin form_vpv hga_drift hga_scale \
  rest_short rest_bye rest_cum rest_travel rest_all totals_month
Rscript scripts/model_v2/eval/run_shots_backtest.R width_choice
# final chain
Rscript scripts/model_v2/eval/tune_shots.R p1c_loc p1c_totals p1c_final p1c_sims
# harness runs (RUNS_1C) and the report
Rscript scripts/model_v2/eval/run_shots_backtest.R <run names from RUNS_1C>
Rscript scripts/model_v2/eval/run_shots_backtest.R report_1c
Rscript tests/model_v2/run_tests.R
```
