# Pre-season list adjustment

This adds a **list adjustment** to the v2 model: off-season trades, free
agency, delistings, retirements and the draft move each team's rating for the
whole season, not just Round 1. It is a switch, off by default. Production
(`v2_production.json`) and the pre-registered 2027 shadow
(`SHADOW_2027`, `phase2-preregistration-2027.md`) are unchanged.

Code: `scripts/model_v2/data/player_lists.R` (lists),
`scripts/model_v2/eval/models/list_adjust.R` (ΔList),
`shots_ratings.R` (`list_adj`, `beta_list`),
`scripts/model_v2/eval/list_adjust_eval.R` (tuning, rules, runs, sims, report).
Generated tables: `list-adjustment-results.md`.

**Headline.** The pre-registered list term fails the rules, so it is not
added to the 2027 shadow and there is no case for 2028.

- **Tuning (2013-2016):**
  - Rule LD picked the `"best22"` definition, and rule LT passed (+5.3 bits).
  - But `beta_list` tuned **negative**, at its lower bound (−0.2): a stronger list predicted worse results than the rating did.
  - That is a correction to the lineup term and to late-season selection, not a list effect (§5).
- **Held out (2017-2026), against production (`p2_prod`):**
  - −5.2 bits [−12.4, +1.9] and +0.141 MAE [+0.027, +0.253].
  - The loss is concentrated in rounds 1-8.
- **Season sims:**
  - Season-start log loss for top 8, top 4 and premiership goes from 0.4074 to 0.4265, +0.019 [+0.001, +0.040, by season]. Brier goes from 0.131 to 0.136.
  - Later cut-offs are unchanged, because results wash the shift out.
- **Recommendation:** keep the switch off. Production and `SHADOW_2027` are unchanged.
- **⚑ Post hoc:** the pure list-movement definition (`"change"`) looks better held out with a positive β than with the β it was tuned to (§6). That is a lead for a new pre-registration, not a result.

| | 2017-26 Δ bits vs `p2_prod` [90%] | Δ MAE [90%] | season-start sim log loss |
|---|---|---|---|
| production (`p2_prod`) | 0 | 0 | 0.4074 |
| **+ list term, `"best22"`, β −0.2 (`ls_prod`, the candidate)** | **−5.2 [−12.4, +1.9]** | **+0.141 [+0.027, +0.253]** | **0.4265** |
| + list term, `"change"`, β −0.105 (`ls_alt`, diagnostic) | −4.9 [−7.5, −2.4] | +0.072 [+0.028, +0.115] | (not run) |
| Layer A (`p2_a`) | −5.4 | +0.172 | |
| Layer A + `"best22"` term (`ls_a`, what the sims use for later rounds) | −19.2 (−13.8 [−22.6, −5.7] vs `p2_a`) | +0.388 | |

## 1. The gap

- Season sims use Layer A ratings, which only learn from results.
- Between seasons every team is regressed toward the mean by the same `carry` (0.65).
- Trades and the draft only enter through Round 1's lineup term:
  - the named 22 (level i), or
  - the expected 22, with departed players replaced by a replacement-level player (level ii, `exp_roster`).
- Arrivals don't count until they are named. Rounds after the next have no lineup term at all.
- So a big trade period doesn't move a team's season projection.

## 2. Method (fixed before any model run)

### 2.1 Lists

- **Source:** `fitzRoy::fetch_player_details_afl(season)` for 2012-2027. Cached as `data_files/model_v2/raw/player_lists_<season>.parquet`.
- **Coverage:**
  - Every season has all 18 clubs, 42-52 players a club, rookies included.
  - So the proxy in the brief (players who played in rounds 1-3) is not needed and not built.
- **Season-s list check:** 99.2-100% of every season's played player-games are by players on that club's list for that season.
- **Leakage:**
  - A historical list is the club's list for the season, not a dated pre-season snapshot.
  - The only players added during a season are mid-season draftees. Anyone whose draft type is mid-season and whose draft year is the season itself is dropped (0-17 a season, from 2019).
  - Everyone else was on the list before Round 1.

### 2.2 Player values

The values are the Phase 2 ones (`lineups.R`, `phase2-layer-b.md` §1.1), unchanged:

- Each player's rate is his recency-weighted AFL Player Rating points per full game, shrunk toward the replacement rate r = 9.31. `d` = 0.95, `n0` = 2.
- His expected share of the game is his recency-weighted time on ground. It is 0.8 with no history.
- History is the player's own, so a traded player brings his rate. A draftee, or anyone with no AFL game, gets r.
- **No leakage:** everything for season s comes from the walk-forward state after every game dated before s's first game. For 2027, that is every game of 2026.

### 2.3 ΔList

For club c and season s, at those rates:

- **best22(c, s):**
  - Every player on c's season-s list is ranked by rate × expected share, and the top 22 are taken (ties by player id).
  - value = Σ rate × share, with the shares rescaled to 18 on-field players (`lu_roster_value()`).
  - No positional constraint.
- **typical(c, s):** c's last 8 games before s, each valued as Σ rate × actual TOG (rescaled to 18), averaged over the games. This is exactly the "typical 22" of the lineup term: the lineups the Layer A rating was earned with.
- **best22_old(c, s):** the same best-22 rule on c's season s−1 list (all of it), at the same rates.

Two definitions were written down before any run. Rule LD (§3) picks one on 2013-2016.

| `list_adj` | ΔList (raw) | what it counts |
|---|---|---|
| `"best22"` | best22 − typical | the new list against the lineups the rating was earned with late last season. Also counts injured players returning, and late-season resting or blooding. |
| `"change"` | best22 − best22_old | only who joined and left the list, at the same rates |

- Each is **centred**: minus its mean over the season's clubs.
  - So the term moves teams relative to each other.
  - The league level stays in `mu` (the ratings are re-centred on the active teams after every game anyway).
  - The raw best22 − typical averages +13 to +18 rating points a season, because a best 22 is always better than the 22 that actually played.
- The second definition was added after one look at the ΔList table, before any model run:
  - Teams that went deep into the finals had already fielded their best 22 late in the season.
  - So "best22" also measures late-season selection, and the brief's aim is list movement.
  - No result had been looked at.

### 2.4 Model term

`list_adj = "best22"` or `"change"`, with `beta_list` in shots of margin per rating point.

- At each season rollover, after the carry, each team's attack and defence both move by `beta_list × ΔList / 2`.
  - So its expected shot margin against any opponent moves by `beta_list × ΔList`, and its expected total doesn't.
- The shift is in the rating itself:
  - The season's results then update from the shifted rating as usual.
  - There is **no separate decay**: if the shift was wrong, the Elo updates (k = 0.084 a game) wear it away; if it was right, they keep it.
  - The season sims read the ratings, so the term is in every simulated game, not only the next round.
- The pass (`sr_process`) and prediction time (`sr_regress`, via `sr_list_shift()`) apply the same shift. A test checks they agree.
- A team without a ΔList for the season is not moved.
- `list_adj = "none"` (the default) or `beta_list = 0` leaves every rating untouched.
- **Overlap with the lineup term:** in early rounds the named-lineup delta L (named 22 − typical 22 of the last 8 games, mostly last season's) still sees the same change.
  - `beta_list` is tuned with the production lineup chain on, so it measures the gain on top of production.
  - A diagnostic (`ls_a_*`) tunes it on Layer A alone, to show the size of the overlap.

## 3. Pre-registration (committed before any tuning or held-out run)

Everything below is in `list_adjust_eval.R` and was committed before
`list_adjust_eval.R tune` first ran.

**Tuning (2013-2016 only).**

- Only `beta_list` is tuned: start 0.1, bounds −0.2 to 0.8, L-BFGS-B on the fast walk-forward log loss (`tune_shots()`, by round).
- Every other parameter is fixed at production, including `carry`.
- Configs:

| config | base | list term | role |
|---|---|---|---|
| `ls_best22` | production (`p2_prod`) | `"best22"` | candidate |
| `ls_change` | production (`p2_prod`) | `"change"` | candidate |
| `ls_a_best22` | Layer A (`p2_a`) | `"best22"` | diagnostic |
| `ls_a_change` | Layer A (`p2_a`) | `"change"` | diagnostic |

**Rules.**

- **LD (definition):** the candidate with the lower tuned 2013-2016 log loss.
- **LT (tuning window, the Phase 2 rule):**
  - The chosen candidate's per-game log-loss gain over production on 2013-2016.
  - Fast walk-forward, round-block bootstrap, B = 5,000, seed 2027.
  - Passes if the 10% quantile is above 0 (`boot_ll_gain()`).
- **Harness runs, 2012-2026:** the unchanged harness, 4,000 samples a game.
  - `ls_prod`: production + the chosen term (the candidate).
  - `ls_a`: Layer A + the same term and β. These are the ratings the sims use for every round after the next. Diagnostic.
  - `ls_alt`: production + the other definition with its own β. Diagnostic, not a candidate.
- **Held out, 2017-2026:**
  - Bits and MAE against `p2_prod` and `p2_a`, overall and for 2021-2026.
  - By round group: Round 1 (with Opening Round), rounds 2-4, 5-8, later rounds and finals.
  - Round-block bootstrap with 90% intervals (`bootstrap_vs()`), as in `phase2-layer-b.md` §1.5.
- **Season sims (2017-2026):**
  - `validate_sims()` from cut-offs at season start and after rounds 6, 12 and 18, with 4,000 sims.
  - Run with and without the term, with the same code, cut-offs and seeds.
  - Log loss and Brier for top 8, top 4 and premiership.
  - **Rule LS:** at the season-start cut-off, the pooled mean log loss over the three events must be no worse with the term.
- **Decision:**
  - **Tier 1 (a flagged 2027 shadow config):** LT passes, the held-out bits gain over `p2_prod` is above 0, and LS passes.
  - **Tier 2 (the case for 2028):** Tier 1, plus the held-out per-game log-loss gain over `p2_prod` (harness rows, round blocks, B = 5,000, seed 2027) has a one-sided 90% lower bound above 0.
  - Switching production on in 2028 would then also need the 2027 shadow check:
    - At the end of 2027, the term's whole-season per-game gain over `b1_prod` must have a 90% lower bound above −0.005 nats a game (about −3 bits a season). This mirrors rule E's keep-B1 test.
    - Rounds 1-8 are reported separately.
- **Fixed:** nothing in production, `SHADOW_2027` or its rules changes. A passing config goes into a separate, flagged post-registration list (`SHADOW_2027_POST`), never into `SHADOW_2027`.

## 4. Results

The full generated tables are in `list-adjustment-results.md`. All intervals are 90%, from round-block bootstraps.

### 4.1 Tuning and rules (2013-2016)

| config | β (shots per rating point) | 2013-16 log loss |
|---|---|---|
| production (`p2_prod` params, fast path) | (none) | 0.53651 |
| `ls_best22` | **−0.200** (at the bound) | **0.53205** |
| `ls_change` | −0.105 | 0.53612 |
| Layer A | (none) | 0.54843 |
| `ls_a_best22` | −0.126 | 0.54709 |
| `ls_a_change` | −0.014 | 0.54843 |

- **Rule LD:** `"best22"`.
- **Rule LT:** +0.00446 nats a game [+0.00042, +0.00839], +5.3 bits. It **passes**.
- **On Layer A alone** (diagnostic):
  - `"best22"` gains +1.6 bits [−1.5, +4.6 in bits].
  - `"change"` gains 0.0.
  - So most of the tuning-window gain is an interaction with the lineup term (§5).
- β = −0.2 is the pre-registered lower bound. It was not widened: a wider bound would have been a new tuning.

### 4.2 Game level, held out

| run − baseline | window | Δ bits [90%] | Δ MAE [90%] |
|---|---|---|---|
| `ls_prod` − `p2_prod` | 2017-2026 | −5.2 [−12.4, +1.9] | +0.141 [+0.027, +0.253] |
| `ls_prod` − `p2_prod` | 2021-2026 | +2.4 [−3.1, +7.7] | +0.045 [−0.084, +0.175] |
| `ls_prod` − `p2_a` | 2017-2026 | +0.2 [−14.6, +15.2] | −0.031 [−0.245, +0.189] |
| `ls_a` − `p2_a` | 2017-2026 | −13.8 [−22.6, −5.7] | +0.216 [+0.101, +0.331] |
| `ls_alt` − `p2_prod` | 2017-2026 | −4.9 [−7.5, −2.4] | +0.072 [+0.028, +0.115] |

By round group, 2017-2026, `ls_prod` − `p2_prod`:

| group | games | Δ bits [90%] | Δ MAE [90%] |
|---|---|---|---|
| Round 1 (with Opening Round) | 101 | −2.3 [−5.9, +1.0] | +0.61 [−0.33, +1.55] |
| rounds 2-4 | 259 | −3.5 [−7.1, −0.0] | +0.27 [−0.29, +0.85] |
| rounds 5-8 | 358 | −1.0 [−4.8, +2.9] | +0.36 [+0.03, +0.65] |
| later rounds and finals | 1,345 | +1.6 [−1.3, +4.6] | +0.02 [−0.05, +0.10] |

- The term moves predictions where it was meant to, in Round 1 to round 8, and it makes them worse there.
- Later, the results have absorbed the shift.
- By season, it loses in 7 of 10 held-out seasons. 2017 is the worst (−3.6 bits) and 2026 the best (+3.9).

### 4.3 Season sims (2017-2026, 4,000 sims, same seeds)

| cut-off | log loss, base | log loss, list | Δ | Brier, base | Brier, list |
|---|---|---|---|---|---|
| season start | 0.4074 | 0.4265 | **+0.0192** | 0.1312 | 0.1355 |
| after round 6 | 0.3103 | 0.3146 | +0.0043 | 0.0983 | 0.0990 |
| after round 12 | 0.2825 | 0.2832 | +0.0008 | 0.0898 | 0.0896 |
| after round 18 | 0.2059 | 0.2054 | −0.0004 | 0.0660 | 0.0659 |

- These are pooled over top 8, top 4 and premiership.
- At season start each event is worse: top 8 +0.033, top 4 +0.010, premiership +0.015.
- **Rule LS fails:** +0.0192, with a by-season bootstrap of [+0.0005, +0.0399].
- The base run reproduces the stored Phase 3 validation (`validation_main.parquet`) exactly.

### 4.4 2027 pre-season effect (sanity table)

These are 10,000 sims of the 2027 fixture (Squiggle) from Round 1, with and without the candidate term. Fixture travel is built from home bases, with no rest features. The full table is in `list-adjustment-results.md`.

| team | ΔList best22 | ΔList change | rating shift (pts) | wins base → list |
|---|---|---|---|---|
| Melbourne | −16.4 | −3.4 | **+12.8** | 12.4 → 15.2 |
| Brisbane Lions | −14.1 | −5.8 | +10.2 | 13.9 → 15.8 |
| Fremantle | −9.5 | −0.2 | +7.0 | 15.1 → 16.3 |
| Geelong | +3.8 | +5.0 | −2.6 | 15.0 → 14.3 |
| Port Adelaide | +5.6 | −12.9 | −4.5 | 9.7 → 8.6 |
| West Coast | +5.9 | +7.6 | −4.8 | 7.6 → 6.8 |
| Gold Coast | +7.0 | +6.7 | −5.2 | 11.5 → 10.4 |
| Essendon | +8.2 | −0.9 | −6.9 | 6.7 → 5.6 |

The table shows why the candidate can't ship:

- It moves teams **against** their list: Melbourne, whose best 22 is 16 rating points below what its late-2026 lineups suggest, gains 13 points of rating.
- The sign comes from what "best22" measures:
  - Teams whose late-2026 lineups were already close to their best 22 (Brisbane, Fremantle, Melbourne) get a negative ΔList.
  - Teams that rested or blooded players late get a positive one.
- The pure list-movement column ("change") is different, and more like what a reader would expect:
  - Port Adelaide is −12.9: six of its best 22 are new to the list, but it lost more than it gained.
  - North Melbourne is +10.3, Hawthorn +6.1.

## 5. Why "best22" tuned negative (2013-2016 only, descriptive)

These correlations are across clubs, 2013-2016 (the tuning window):

| | ΔList best22 | ΔList change | lineup L, rounds 1-4 | last season's wins |
|---|---|---|---|---|
| ΔList best22 | 1 | 0.54 | **0.66** | **−0.46** |
| ΔList change | 0.54 | 1 | 0.40 | 0.06 |

- **"best22" is mostly the named-lineup delta again.**
  - It correlates 0.66 with the early-season named-lineup delta that B1 already applies (+0.92 points per rating point).
  - In Round 1 the typical 22 is last season's, so the two measure nearly the same thing.
  - A negative β_list partly undoes B1 in rounds 1-8. Phase 2 found B1 gains nothing in Round 1 (`phase2-layer-b.md` §6).
  - On Layer A alone (no B1) the tuned β is smaller (−0.13) and gains only +1.6 bits.
- **It is also a proxy for last season's strength (−0.46).**
  - Weak teams rest and blood players late, so their best 22 looks much better than their late lineups.
  - A negative β then keeps weak teams weaker than the carry (0.65) does: extra persistence, not a list effect.
  - Held out, that extra persistence hurts (`ls_a` −13.8 bits).
- **"change" is the clean list-movement measure.** It is uncorrelated with last season's wins (0.06). On 2013-2016 it carries no information beyond Layer A (β −0.01 on Layer A) and a little negative on top of B1.

## 6. ⚑ Post-hoc diagnostic: fixed-β sweep

This was added after the held-out results were seen (`list_adjust_eval.R diag`). It is not a candidate, and no rule uses it. The table gives fast walk-forward bits relative to β = 0:

| base | definition | β | 2013-16 Δ bits | 2017-26 Δ bits |
|---|---|---|---|---|
| production | best22 | −0.2 | +5.3 | −5.3 |
| production | best22 | +0.1 | −5.9 | −3.6 |
| production | change | −0.1 | +0.5 | −4.7 |
| production | change | +0.1 | −1.3 | +2.7 |
| production | change | +0.2 | −3.4 | +3.4 |
| Layer A | change | +0.1 | −0.5 | +4.1 |
| Layer A | change | +0.2 | −1.8 | +6.1 |
| Layer A | change | +0.3 | −4.0 | +6.1 |

- **"best22" loses held out at any non-zero β.** There is no version of it worth pursuing.
- **"change" with a positive β (the intuitive direction) gains held out:**
  - +3 to +6 bits, more on Layer A than on production (B1 already sees part of it).
  - It loses a little on 2013-2016.
  - In 2013 the player values have only one season of history (2012), so the tuning window's list values are the noisiest of the series.
- This is suggestive, but it is chosen on test seasons. It cannot be adopted on this evidence (§7).

## 7. Recommendation

**Do not switch the list term on, and do not add it to the 2027 shadow.**

- By the pre-registered rules, tier 1 fails on all three counts that matter: held-out bits (−5.2), held-out MAE (+0.14), and season-start sims (+0.019 log loss).
- `SHADOW_2027` and `v2_production.json` are unchanged, and no `SHADOW_2027_POST` list was created.
- Production still has the Round 1 list check (`exp_roster`): departed players are replaced by a replacement-level player in the expected 22.

**Case for 2028:** none from this analysis. If the model owner wants list movement in the season projections, the honest route is a new, explicitly post-hoc experiment, flagged as chosen after seeing 2017-2026:

- `list_adj = "change"` with β fixed in advance (for example 0.15 shots per rating point, from §6). Do not tune it again on history.
- Run it in shadow through 2027 and judge it on 2027 alone, with the end-of-season rule written in §3 (lower bound of the per-game gain over `b1_prod` above −0.005), plus a rounds 1-8 view.
- 2027 gives one season, 18 club-level shifts and about 70 games in rounds 1-8, so a pass would be weak evidence. Two seasons (2027-2028) would be needed before production.

That would be the model owner's decision; this document doesn't make it.

**Limits of the method,** fixed before the runs:

- **Values ignore age.** Departing veterans are valued at their end-of-season rate and draftees at the replacement rate. So "change" overstates losses of old players and understates young players' growth.
- **No positional constraint** on the best 22.
- **Lists are seasonal, not dated snapshots.** Mid-season draftees are dropped; any other in-season additions are not identifiable.
- **No injury lists.** A long-term injured player on the list counts in the best 22.

## 8. Flags

- **The "change" definition** was added after one look at the ΔList table (no outcomes), before any model run (§2.3).
- **§5 (correlations)** uses 2013-2016 only and is descriptive.
- **§6 (fixed-β sweep)** ⚑ was added after the held-out results were seen. It is not a candidate.
- No configuration was added, re-tuned or chosen after seeing 2017-2026 results.

## 9. Tests

`tests/model_v2/test-list-adjust.R`:

- The switch is off by default and production doesn't use it.
- With the switch off (or with β = 0, or with `list_adj = "none"` and β ≠ 0), the stored `p2_prod` backtest reproduces exactly: harness probabilities, margins, scores and lineup sources for 2019 rounds 1-2, and the fast path.
- **No leakage:**
  - ΔList for season s is unchanged when every player-game on or after s's first game is perturbed.
  - A season's value uses only its own list, plus the previous one for "change".
  - Mid-season draftees are excluded.
- The best-22 rule and the centring behave as specified.
- The shift is β × ΔList / 2 on attack and defence, the same in the pass (`sr_process`) and at prediction (`sr_regress`), and it moves the predicted shot margin by β × (ΔList_home − ΔList_away).
- The cached ΔList lookup is right for each definition, and teams without a ΔList are not moved.

## 10. Reproduce

```bash
scripts/model_v2/setup/install_r.sh                                  # if tidymodels/xgboost missing
Rscript scripts/model_v2/data/player_lists.R 2012 2027                # lists -> raw/player_lists_<season>.parquet
Rscript scripts/model_v2/eval/models/list_adjust.R                    # ΔList -> list_deltas.parquet
Rscript scripts/model_v2/eval/list_adjust_eval.R tune rules           # 2013-2016 -> tuning/shots_ls_*.json, list_rules.json
Rscript scripts/model_v2/eval/list_adjust_eval.R runs sims y2027 decide
Rscript scripts/model_v2/eval/list_adjust_eval.R diag report          # ⚑ sweep, then list-adjustment-results.md
Rscript tests/model_v2/run_tests.R
```

## 11. Follow-up: carry the lineup term into the season sims

**The question.** Game predictions already use the selected teams (B1). Can the season sims use the same thing?

- Today the sims apply the lineup term only to the next round, and every later game is Layer A.
- This follow-up carries each team's current lineup term into its remaining games.
  - It uses production's chain and coefficients: named β 0.253, expected β 0.103, typical 22 over 8 games.
  - It fades linearly over the team's next 8 games: weight 1 for the next game, then 7/8, and so on, reaching 0 at the 9th. By then the typical 22 is this season's lineups.
- Nothing is tuned.

**Pre-registration.** This was committed before the run, in `scripts/model_v2/eval/lineup_carry_eval.R`.

- **Variants**, all on the 2017-2026 validation (cut-offs at season start and after rounds 6, 12 and 18; 4,000 sims; the same seeds as `validate_sims()`):

| variant | lineup term in the sims |
|---|---|
| `none` | none: Layer A in every game (the stored production validation) |
| `next` | next round only, weight 1 (what the live weekly run does) |
| `carry` | carried with the 8-game fade, chain named > expected |
| `carry_exp` | carried, expected level only. At season start the expected 22 gets the Round 1 list check (departed players replaced by a replacement-level player): what is known before teams are named. |

- **Rule:** season-start cut-off, pooled mean log loss over top 8, top 4 and premiership, with a by-season bootstrap (B = 5,000, seed 2027, 90%).
  - `carry` against `next`: **promising** (worth a 2027 shadow log) if Δ < 0; a **case for the production sims** if the upper bound is also < 0.
  - `carry_exp` against `none` is judged the same way.
- Brier, the other cut-offs and the wins error are reported, not ruled on.
- **Caveat:** historical named lineups are the teams that played, so `next` and `carry` are slightly optimistic.

**Result.** The generated tables are in `lineup-carry-results.md`. The `none` variant reproduces the stored production validation exactly.

| season start, pooled log loss | value | Δ [90%, by season] | rule |
|---|---|---|---|
| `none` (Layer A in every game) | 0.4074 | | |
| `next` (production today) | 0.4060 | −0.0014 [−0.0026, −0.0001] vs `none` | |
| **`carry` (named chain, 8-game fade)** | **0.4006** | **−0.0054 [−0.0086, −0.0022] vs `next`** | **case for the production sims** |
| `carry_exp` (expected 22 + list check) | 0.4081 | +0.0008 [−0.0000, +0.0016] vs `none` | fails |

- **`carry` improves every event at season start:** top 8 0.5745 → 0.5688, top 4 0.4444 → 0.4365, premiership 0.1991 → 0.1966.
- It also helps after rounds 6 and 18 (−0.0017 and −0.0036 against `next`), but is worse after round 12 (+0.0050). Those cut-offs are reported, not ruled on.
- **The gain comes from the selected teams, not from the list.**
  - Carrying the pre-selection expected 22, even with the Round 1 list check, gains nothing.
  - So the useful season-start information is who is actually picked: fitness, availability and the new recruits who make the side. Last season's 22 with departures blanked out doesn't carry it.
- **Caveat:** history's named teams are the ones that played, while the live run sees the Thursday team. Late changes are a small optimism, the same as in Phase 2.

**Recommendation.**

- In the season sims, carry the named-lineup term into each team's next 8 games with the linear fade, **once teams are named**.
- Before teams are named, keep today's behaviour (next round only).
- It is a sims-only change: game predictions are unchanged, and nothing is tuned.
- Switching it on changes the published ladder projections, so it is the model owner's decision.

**Decision taken (17 December 2026):** the model owner switched it on.

- **Where:**
  - `simulate_season(carry = )` with `lineup_carry_terms()` / `lineup_carry_game_terms()` in `sims/season_sims.R`.
  - Called from `run_weekly_v2.R` by default. `V2_LINEUP_CARRY=0` turns it off.
- **What it does:**
  - Each named team's lineup term (β 0.253 × L_named) is carried into its next 8 games with the linear fade.
  - The next round keeps production's own lineup term.
  - Teams that aren't named carry nothing, so runs before selection are unchanged.
- **Logging:** the run log records `carry_teams`.
- **Unchanged:** game predictions, `v2_production.json` and `SHADOW_2027`.
- **Tests** (`tests/model_v2/test-lineup-carry.R`) check:
  - the fade;
  - that no carry, or a zero carry, leaves the sims identical;
  - that the live construction equals the evaluated `carry` variant game for game.
