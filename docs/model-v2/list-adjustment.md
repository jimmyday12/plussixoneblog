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

<!-- RESULTS -->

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
