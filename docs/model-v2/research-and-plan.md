# PlusSixOne model v2: research and phased plan

Status: **planning**, nothing in the live pipeline has changed. Decisions recorded in §5.
Written December 2026, ahead of the 2027 season (Round 1 is currently fixtured for 17 March 2027).

---

## 1. Where we are today

### The current model (`scripts/weekly_data_process/new_elo_model.R`)

- Single team Elo rating, updated on **win/loss only**. Margin is thrown away.
- Five tuned parameters: venue-experience log ratio (`v`), `base_k`, `carryOver`, `finals_k_mult`, `B`.
- Tuned on **Brier score**, with every season from 1997 weighted equally (`scripts/tuning_elos.R`).
- Win probability comes from the Elo sigmoid. The margin comes from a *separate* cubic regression of margin on probability (`fit_margin_calibration`), so the two forecasts are not derived from one model.
- Simulations draw a winner from the probability and then attach a deterministic margin. There are **no simulated scores**, so percentage can't be computed properly:
  - pre-season, `Perc` is hard-coded to 100 (see `AFLM_sims_combined.csv` for 2027 right now);
  - in season, `predict_perc()` back-fills for/against from each team's average with a fixed SD of 20.
- Monash "gauss" tips use a fixed `Std. Dev. = 40` for every game.

### How it scores on Squiggle

Pulled from `api.squiggle.com.au` (bits and MAE are summed or averaged over every game each model tipped):

| Season | PlusSixOne bits | Rank (bits) | PlusSixOne MAE | Rank (MAE) | Best bits | Best MAE |
|---|---|---|---|---|---|---|
| 2025 | 25.23 | 28 / 28 | 29.07 | 28 / 28 | 51.73 (Punters) | 25.84 (Wheelo) |
| 2026 | 46.91 | 20 / 31 | **24.92** | 4 / 31 | 55.20 (Don't Blame the Data) | 24.62 (Wheelo) |

The 2026 rebuild was a big step up. MAE is already near the top, but **bits is about 8 behind the leaders** (roughly 0.04 bits a game).

A quick check on the 2026 probabilities (216 games, in-sample, so it's optimistic):

| Change to 2026 probabilities | Bits |
|---|---|
| As submitted | 46.91 |
| Sharpen by 1.2× on the logit scale | 48.25 |
| 50/50 logit blend with the betting market (Squiggle "Punters") | 52.23 |
| 75/25 market blend | 53.03 |

Calibration table (favourite's probability vs how often the favourite actually won):

| Favourite prob | Games | Favourite won |
|---|---|---|
| 0.5–0.6 | 55 | 47% |
| 0.6–0.7 | 63 | 61% |
| 0.7–0.8 | 47 | 79% |
| 0.8–0.9 | 43 | 95% |

**Takeaway:** the model is a little under-confident at the top end, but recalibrating is only worth ~1 bit. The rest of the gap to the leaders is **information the model doesn't have**: margins, lineups and player quality, and the kind of information the market prices in.

### Squiggle metric definitions (checked against the API data)

- **Bits**, per game, using `p` = the probability given to the team that won:
  - correct tip: `1 + log2(p)`
  - incorrect tip: `1 + log2(1 - p)` (where `p` is the tipped team's probability)
  - draw: `1 + 0.5 * log2(p * (1 - p))`
  - Summed over games, **maximising bits is exactly the same as minimising log loss**. We should tune on log loss, not Brier.
- **MAE**: `|predicted home margin - actual home margin|`, averaged. The forecast that minimises expected absolute error is the **median** of the predicted margin distribution, not the mean. That matters once we have skewed score distributions.

---

## 2. Research: what works in AFL and other sports

### 2.1 Team-strength backbones

| Approach | Used by / reference | Notes for us |
|---|---|---|
| **Win/loss Elo** | PlusSixOne today; [PlayerRatings vignette](https://stat.ethz.ch/CRAN/web/packages/PlayerRatings/vignettes/AFLRatings.pdf) | Simple, but discards margin information. Most of the Squiggle leaders use margins or scores. |
| **Glicko / Glicko-2** | Glicko Ratings (Squiggle); [PlayerRatings::glicko](https://search.r-project.org/CRAN/refmans/PlayerRatings/html/glicko.html) | Adds a rating-uncertainty term. Useful for start-of-season and expansion-team uncertainty (Tasmania in 2028). |
| **Offensive + defensive score ratings** (MoSSBODS / MoSHBODS) | Matter of Stats ([2015 method post](https://www.matterofstats.com/mafl-stats-journal/2015/7/4/rating-teams-based-on-scoring-ability), [2021 update](https://mafl-online.squarespace.com/mafl-stats-journal/2020/2/12/updating-the-mos-twins-for-the-2021-season)) | Each team has an attack rating and a defence rating, updated from **scoring shots** or points. This gives a predicted score for each team, which is exactly what we need for percentage. MoSSBODS rates on scoring shots, which are less noisy than points because conversion is largely luck. |
| **Venue Performance Values** | Matter of Stats | A per-team, per-venue adjustment built from performance against expectation at that venue over about 6 years, shrunk to a default (0 in the home state, about −9 points out of state until 8 games played there). A more data-driven version of our venue-experience ratio. |
| **Dynamic state-space / Kalman filter** | [Glickman & Stern 1998 (NFL)](https://arxiv.org/html/2308.02414v3); [AFL state-space thesis](https://openjournals.maastrichtuniversity.nl/Marble/article/view/613); [Duffield et al. 2024, JRSS C](https://arxiv.org/abs/2308.02414v2) | The principled version of Elo. Team strength is a latent AR(1) or random walk, updated by a Kalman filter on margins or scores. You get uncertainty for free, which feeds the sims directly. |
| **Time-decayed regression** (Dixon–Coles style) | Soccer standard; [goalmodel R package](https://github.com/opisthokonta/goalmodel) | Refit attack/defence for every team on all recent games, with exponentially decaying weights. Easy to add covariates such as travel and rest. |

### 2.2 Predicting scores (needed for proper simulation)

- **Soccer score models**: independent Poisson, then [Dixon–Coles](https://arxiv.org/pdf/2307.02139), bivariate Poisson and negative binomial ([Michels et al.](https://arxiv.org/pdf/2307.02139); [dependence paper](https://arxiv.org/pdf/2103.07272)). AFL scores are large enough that Poisson isn't right as-is. The structure carries over, though: a predicted mean per team, a dispersion and a correlation term.
- **AFL-specific structure**: points = 6 × goals + behinds. A natural generative model is:
  1. scoring shots for each team ~ negative binomial (or normal) with mean from attack vs defence, venue and other features;
  2. goals | scoring shots ~ binomial(conversion rate), where conversion is regressed hard toward the league mean (it's mostly noise);
  3. points = 6 × goals + behinds.

  Sampling this gives realistic scores, for and against, and percentages in the sims. We already have goals and behinds for every game back to 1897.
- **Home and away score correlation**: the two teams' scores are correlated (game pace, weather). Model it with a shared game-level effect or a copula, and check that simulated total and margin SDs match history.

### 2.3 Player strength and lineups

- **Wheelo Ratings** (top 10 on both metrics in 2025 and 2026) blends a team rating with the summed ratings of the selected players. Each player's rating is a recency-weighted average of their past ratings. (From their methodology page. I couldn't fetch it from this environment, so the details are from search summaries.)
- **Matter of Stats MoSHPlay** ([2018](http://www.matterofstats.com/mafl-stats-journal/2018/10/7/a-first-attempt-at-combining-afl-team-and-player-data-in-a-predictive-model), [2021](http://www.matterofstats.com/mafl-stats-journal/2021/1/26/updating-the-player-based-moshplay-forecaster)) found that adding player data to team ratings improved margin forecasts, and that **AFL Player Ratings** worked better than SuperCoach scores.
- **FiveThirtyEight**: NFL Elo had a [quarterback adjustment plus travel and rest terms](https://fivethirtyeight.com/methodology/how-our-nfl-predictions-work); NBA team ratings were built [entirely from player projections (RAPTOR)](https://fivethirtyeight.com/methodology/how-our-nba-predictions-work/), minute-weighted, and blended with Elo according to how similar tonight's lineup is to recent lineups. The "lineup-similarity blend" is a good pattern for us: lean on team ratings when the 22 is unchanged, and lean on player ratings when there are lots of ins and outs.
- **Data available through fitzRoy**:
  - `fetch_player_stats_afl()`: AFL.com.au stats, about 2012 onwards, including AFL Player Rating points.
  - `fetch_player_stats_fryzigg()`: richer stats including SuperCoach, AFL Fantasy and rating points, about 2012 onwards.
  - `fetch_player_stats_afltables()`: basic stats back to the 1960s and beyond.
  - `fetch_lineup()`: selected teams from AFL.com.au, available after Thursday team announcements.

  `data_files/raw-data/stats.rds` (86 MB, last updated Sep 2026) may already hold most of the historical player stats.

### 2.4 Travel, home ground, rest

- A study of AFL outcomes ([PubMed 28488906](https://www.ncbi.nlm.nih.gov/pubmed/28488906)), per 10 matches: playing away ≈ **1.5 extra losses**, travelling ≈ **0.7 extra losses**, days' break ≈ **trivial**.
- Home advantage differs by club. Non-Victorian clubs have larger home advantages ([Clarke, Swinburne](https://figshare.swinburne.edu.au/articles/journal_contribution/Home_advantage_in_the_Australian_football_league/26285230)), which fits with familiarity and crowd being more important than the "home" label.
- [Time-variant Bradley–Terry analysis of AFL factors](https://arxiv.org/pdf/2405.12588) is a recent academic treatment worth reading in full.
- FiveThirtyEight NFL: about 4 Elo points per 1,000 miles travelled; a bye-week rest bonus.
- **Our current finding** (from the 2026 tuning) was that interstate and rest flags added nothing on top of the venue-experience ratio. That was tested inside a win/loss Elo. They deserve a re-test with a margin model and continuous features (km travelled, time zones crossed, days' rest differential, 6-day breaks after travel).

### 2.5 Play style

- [Moffatt et al. 2025](https://vuir.vu.edu.au/48541/1/Classifying_and_quantifying_team_playing_styles_in_the_Australian_Football_League.pdf) clustered AFL teams (2013–2019) into offensive, transition and scoring styles, 12 combined styles in all. Adding style to a margin model gave only a **small improvement (≈2%)** over plain performance indicators.
- Implication: style is worth testing, especially **style-versus-style interactions** (for example, a contested-possession team against an uncontested-chain team) and as a way to set the **total-score** forecast. Don't expect it to move bits much. Treat it as an experiment, not a pillar.

### 2.6 Machine-learning practice in sports prediction

- Common pattern: a strong rating model as the backbone, then **gradient boosting or regularised regression on the residual**, using contextual features (lineups, travel, rest, weather), then **probability calibration**. GBMs on raw features alone tend to underperform good rating systems, because the sample is only about 200 games a season.
- **Evaluate walk-forward only.** Train on everything before round *r*, predict round *r*, then step forward. Random cross-validation leaks future information through ratings.
- **Ensembles and stacking**: the Squiggle "Aggregate" is mid-to-high on bits. A small stack of two or three different models, weighted on out-of-sample log loss, usually beats any single member.
- **Betting market**: Squiggle's "Punters" model (the market) was #1 on bits in 2025 and #3 in 2026, and many top models use odds as a feature. **Decision: not used in v2** (see §5).

---

## 3. Design principles for v2

1. **One generative model per game** producing a full predicted distribution of home and away scores. Probability, margin, SD and simulated scores all come from it, so they agree with each other.
2. **Tune on what Squiggle scores.** Log loss (= bits) for probabilities. MAE for margins, using the predictive median. Weight recent seasons more heavily than 1997, because the game has changed.
3. **Walk-forward backtest harness first**, before any modelling. Every idea goes through the same harness and the same scorecard.
4. **Same output files, same columns.** New information (predicted scores, intervals) is only ever *added* as new columns or files.
5. **Built alongside, not on top.** v2 lives in its own folder and workflow and writes to its own output folder until a single switch-over commit.
6. **Stay in R.** The pipeline, fitzRoy, the Quarto site and GitHub Actions are all R. `tidymodels`, `xgboost`/`lightgbm`, `glmmTMB`/`brms`, `mgcv` and `KFAS` cover everything here.

---

## 4. Phased plan

The live pipeline (`data_process.yaml`, `weekly-monash-tips.yaml`, everything under `scripts/weekly_data_process/`, everything in `data_files/processed-data/`) is **not touched until Phase 5**.

### Phase 0: Foundations (now → mid-January)

**Goal:** an honest scorecard and clean data, with no modelling yet.

- New folder `scripts/model_v2/` (not sourced by the live pipeline).
- **Data layer** (`scripts/model_v2/data/`):
  - match table from the existing `AFLM.rds` (scores, goals, behinds, venue, date);
  - venue table with lat/long, state and time zone; team home-base table. This restores the distance data that `1-get-data.R` currently drops;
  - player stats and lineups via fitzRoy (AFL and fryzigg sources, 2012+), cached to `data_files/model_v2/raw/` so backtests don't re-scrape;
  - Squiggle historical tips for every model (2017+) as benchmarks.
- **Backtest harness** (`scripts/model_v2/eval/`):
  - walk-forward by round, 2012–2026, with a "recent" view of 2021–2026;
  - scorecard: Squiggle bits, MAE, tips correct, log loss, Brier, calibration table, score RMSE (per team score), and PIT/coverage of the predicted score distribution;
  - side-by-side with v1 Elo (reproduced exactly), Squiggle Aggregate and Punters.
- **Exit criteria:** the harness reproduces v1's 2026 Squiggle numbers (46.9 bits / 24.9 MAE) to within rounding.

### Phase 1: Score-model backbone (mid-January → mid-February)

**Goal:** replace win/loss Elo with a model that predicts each team's score.

Candidates, all run through the harness:

1. **Attack/defence rating system** (MoSSBODS-like), updated on scoring shots, with conversion modelled separately. Venue Performance Values replace the venue-experience ratio.
2. **Kalman / state-space** attack/defence model (via `KFAS` or hand-rolled), which gives rating uncertainty directly.
3. **Time-decayed hierarchical regression** (`glmmTMB`): team attack/defence random effects, exponential time weights, fixed effects for venue, travel and rest.

Plus:

- a score distribution: negative binomial scoring shots × binomial conversion, with a home/away correlation term, checked against historical totals, margins and draw rates;
- probability = P(simulated margin > 0) (+ ½ P(draw)), and margin = median;
- a calibration layer (temperature or Platt scaling), fit walk-forward.

**Exit criteria:** beats v1 on walk-forward bits and MAE over 2018–2026 and in the recent view, and the predicted score intervals are well calibrated.

### Phase 2: Feature engineering and ML layer (February → ongoing)

**Goal:** add the information the leaders have. Each feature family is its own experiment, recorded in the harness.

| Family | Features | Expected value |
|---|---|---|
| **Player strength / lineups** | Sum or weighted sum of player ratings for the named 22 (AFL rating points, SuperCoach, or our own rating); ins/outs vs the previous week; lineup similarity to recent games; games-played experience; debutants | **High.** This is the clearest gap to Wheelo, MoS and others. |
| **Travel & venue** | km travelled, time zones, interstate flag, VPVs, ground dimensions | Medium |
| **Schedule** | days' rest, rest differential, short breaks after travel, post-bye | Low–medium |
| **Play style** | rolling team stat profiles (contested possession, inside 50s, clearances, kick:handball, uncontested marks, tackles), style clusters, style × style interactions | Low for margin; maybe useful for totals |
| **Weather** (optional) | rain and wind at venue (Open-Meteo history) | Low for margin; useful for totals and score SD |

Models: glmnet and a GAM on backbone ratings + features, and xgboost/lightgbm on the **residual** of the backbone. Stack the members on walk-forward log loss.

**Timing note:** lineups arrive Thursday night, but the current workflow runs from Thursday to Monday and Monash tips go in on Wednesday. Phase 2 needs a "pre-teams" prediction (expected lineup = last week's 22, adjusted for known injuries) and a "post-teams" update. We could also add a Thursday-night workflow run.

**Exit criteria:** each adopted feature family improves walk-forward bits or MAE by more than noise (bootstrap the per-game differences).

### Phase 3: Simulation and outputs (February → early March, in parallel with Phase 2)

**Goal:** proper season simulation with real for and against.

- `scripts/model_v2/sims/`:
  - draw team strengths **once per simulation** from their uncertainty (as `perturb_elos_new` does now, but scaled by the model's own uncertainty rather than the spread of ratings);
  - simulate every remaining game's goals and behinds → points for and against → **real percentage**;
  - ladder sorted by premiership points, then percentage;
  - finals sims reuse the same game simulator (wildcard round included).
- **Output contract:** v2 writes the exact same files and columns as today:
  - `AFLM_results.csv`, `AFLM_predictions.csv`, `AFLM_predictions_history_<yr>.csv`, `AFLM_elo.csv`, `AFLM_sims_combined.csv`, `AFLM_sims_history.csv`, `AFLM_home_away_ongoing.csv`;
  - `raw-data/predictions.csv` (Monash), `current_elo.csv`, `AFLM.rds`, `AFLM_sims.rds`;
  - additive extras only, e.g. `Home.Score.Pred`, `Away.Score.Pred`, `Margin.SD`, and `Perc` that's real instead of 100.
- **What goes in the "ELO" columns:** the site plots ELO. v2 publishes a single combined team rating (attack + defence, in points), rescaled to the familiar ~1500 scale, so `AFLM_elo.csv` keeps its shape.
- Contract tests in `tests/testthat/` that run against the v2 output folder: same columns, types, 18 teams, probabilities in [0,1], ladder sums, and so on.
- **Monash gauss**: submit the per-game predicted SD instead of a flat 40.

### Phase 4: Shadow running (late February → switch-over)

- New workflow `model_v2.yaml` on the same schedule. It writes **only** to `data_files/model_v2/processed-data/` and is in its own `concurrency` group so it never races `data_process.yaml` on `git push`.
- v1 stays live and stays the Squiggle and Monash submission.
- Optional: a hidden page on the Quarto site, or a local report, comparing v1 and v2 each round.

### Phase 5: Switch-over (go/no-go)

- **Go criteria:** Phase 1–2 backtest wins hold up, shadow rounds show no regression, contract tests pass, the site renders against v2 outputs (checked with a local Quarto render pointed at the v2 folder).
- **Switch:** one PR that sets `MODEL_VERSION=v2` in `data_process.yaml` and has `weekly_data_process.R` dispatch on it. The old code stays in place.
- **Rollback:** flip the flag back. Nothing is deleted until the end of the 2027 season.

### Phase 6: Later

- Our own player rating, as a box-score plus-minus fitted on margins.
- **Tasmania (2028)**: an expansion-team prior using Gold Coast (2011) and GWS (2012) as history, plus Glicko-style high uncertainty.
- Reuse the stack for AFLW.

### Indicative calendar

| When | Phase |
|---|---|
| Dec → mid-Jan | 0: data + harness |
| mid-Jan → mid-Feb | 1: score backbone |
| Feb → Mar (continuing in season) | 2: features (lineups first) |
| Feb → early Mar | 3: sims + output contract |
| late Feb → early Mar | 4: shadow (pre-season replay) |
| before R1 | 5: switch |

**The switch happens before Round 1.** Because of the layered fallback (§5), shadow running is compressed into pre-season: replaying the 2026 season round by round through the full v2 workflow, plus the Round 0 and Round 1 2027 predictions. If Layer B (lineups) isn't ready or doesn't beat the backbone, v2 ships with Layer A only and Layer B is turned on mid-season.

| Target date | Milestone |
|---|---|
| mid-Jan | Phase 0 done: harness reproduces v1 2026 numbers |
| mid-Feb | Phase 1 done: score backbone beats v1 in backtest |
| end-Feb | Phase 3 done: v2 sims + output contract tests pass; v2 workflow running in shadow |
| early Mar | Layer B go/no-go; full 2026 replay through v2 workflow; site render check |
| ~10 Mar | Phase 5 switch (before the R1 Monash deadline) |

---

## 5. Decisions (agreed December 2026)

1. **No betting odds.** They're not used as a feature, a blend or a benchmark input to the model. Squiggle "Punters" can still appear in the scorecard as a reference line.
2. **R only.**
3. **Switch before Round 1 (17 March 2027), with a layered fallback:**
   - **Layer A, backbone:** the score model (Phase 1) plus travel/venue/rest features. It needs only fixture and results data, so it always runs.
   - **Layer B, lineup adjustment:** a player-strength adjustment added on top of Layer A. It's built so that zero adjustment means "trust the backbone".
   - **Fallback order:** announced lineup → expected lineup (last week's 22 for each team) → no adjustment (Layer A only). The fallback level used is written into the outputs (e.g. a `Lineup.Source` column) and logged.
   - Any error in Layer B (fetch failure, team-name mismatch, missing players) degrades to the next level and never fails the run.
   - Layer B only switches on if it beats Layer A in the walk-forward backtest. Otherwise v2 ships as Layer A alone and Layer B keeps being developed in shadow.
   - The `MODEL_VERSION` flag to fall back to v1 stays in place for the 2027 season.

---

## Sources

- Squiggle API: `api.squiggle.com.au` (`q=sources`, `q=tips;year=2025|2026`), used for the leaderboard tables and the bits check above
- [Squiggle leaderboard](https://squiggle.com.au/leaderboard/)
- [Matter of Stats: rating teams on scoring shots (2015)](https://www.matterofstats.com/mafl-stats-journal/2015/7/4/rating-teams-based-on-scoring-ability)
- [Matter of Stats: updating the MoS twins (VPVs)](https://mafl-online.squarespace.com/mafl-stats-journal/2020/2/12/updating-the-mos-twins-for-the-2021-season)
- [Matter of Stats: combining team and player data (2018)](http://www.matterofstats.com/mafl-stats-journal/2018/10/7/a-first-attempt-at-combining-afl-team-and-player-data-in-a-predictive-model)
- [Matter of Stats: MoSHPlay update (2021)](http://www.matterofstats.com/mafl-stats-journal/2021/1/26/updating-the-player-based-moshplay-forecaster)
- [Wheelo Ratings methodology](https://www.wheeloratings.com/afl_methodology.html)
- [FiveThirtyEight: NFL methodology](https://fivethirtyeight.com/methodology/how-our-nfl-predictions-work)
- [FiveThirtyEight: NBA methodology](https://fivethirtyeight.com/methodology/how-our-nba-predictions-work/)
- [PlayerRatings AFL vignette](https://stat.ethz.ch/CRAN/web/packages/PlayerRatings/vignettes/AFLRatings.pdf)
- [AFL state-space model (Maastricht)](https://openjournals.maastrichtuniversity.nl/Marble/article/view/613)
- [Duffield, Power & Rimella: state-space skill rating](https://arxiv.org/html/2308.02414v3)
- [Michels, Ötting & Karlis: extending Dixon–Coles](https://arxiv.org/pdf/2307.02139)
- [Dependence in football scores](https://arxiv.org/pdf/2103.07272)
- [goalmodel R package](https://github.com/opisthokonta/goalmodel)
- [Time-variant Bradley–Terry for AFL](https://arxiv.org/pdf/2405.12588)
- [AFL travel/away/rest outcome study](https://www.ncbi.nlm.nih.gov/pubmed/28488906)
- [Home advantage in the AFL (Clarke)](https://figshare.swinburne.edu.au/articles/journal_contribution/Home_advantage_in_the_Australian_football_league/26285230)
- [Moffatt et al.: AFL playing styles](https://vuir.vu.edu.au/48541/1/Classifying_and_quantifying_team_playing_styles_in_the_Australian_Football_League.pdf)
- [fitzRoy reference](https://cran.r-project.org/web/packages/fitzRoy/refman/fitzRoy.html)
