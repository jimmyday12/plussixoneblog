# v2 production config and the 2027 shadow pre-registration

Written 16 December 2026, after Phase 2 (`phase2-layer-b.md`) and before any
2027 game. Every historical season has now been looked at, so 2027 is the first
clean test of the Layer B choices. Everything below is fixed in code in
`scripts/model_v2/eval/shadow_2027.R` and committed before Round 0. None of it
may be changed after the 2027 games start. A change during the season is a
new experiment that has to be flagged.

## Production (ships before Round 1)

`v2_production_params()` saves to `data_files/model_v2/tuning/v2_production.json`. It is exactly the Phase 2 chain run `p2_prod`:

| part | setting |
|---|---|
| backbone | `p1c_final` with form off (`fast = "none"`), walk-forward width `width_wf = 10` |
| Layer B | B1, named lineups: `beta_lu = 0.253` shots per rating point, typical 22 over the last 8 games |
| fallback | per game, named → expected (last game's 22, `beta_lu_exp = 0.103`) → none (Layer A exactly) |
| logging | `lineup_source` per game; the Layer A prediction (`layer_a`) is logged alongside |

Turning Layer B off is `lineup = "none"`. That reproduces Layer A exactly, as a test checks.

## Shadow configurations (`SHADOW_2027`)

These run every round alongside production. They are not tuned: every value is fixed here.

| config | what |
|---|---|
| `layer_a` | Layer A only: the no-lineup reference |
| `b1_prod` | production |
| `b1_half` | B1 with β halved (0.127) |
| `b1_exp_beta` | named lineups with the expected level's β (0.103) |
| `b1_cap12` | B1 with \|L_home − L_away\| capped at 12 rating points |
| `expected_only` | level (ii) only: last game's 22 with β 0.103, never the named team |
| `b2_noint` | B2 glmnet residual layer on Layer A with no intercept (Phase 2 hyper-parameters), so it can't absorb home bias |

## Decision rules

Every rule uses per-game log loss from the harness rows of 2027. The bootstrap
is by round (B = 5,000, seed 2027), and the bounds are the 10% and 90%
quantiles of the resampled mean gain.

- **Rule M (mid-season, once, after Round 12; finals excluded).** Switch Layer B
  off for the rest of 2027 if both hold:
  - B1 trails Layer A by more than 5 bits;
  - the 90% upper bound of B1's per-game gain over Layer A is below 0.

  Otherwise B1 stays on.
- **Rule E (end of 2027, finals included).**
  - An alternative replaces B1 for 2028 if its gain over `b1_prod` has a 90% lower bound above 0. If several pass, the one with the largest mean gain replaces B1.
  - B1 itself is kept only if the lower bound of its gain over Layer A is above −0.005 nats a game, about −3 bits a season. Otherwise 2028 starts on Layer A, and any passing alternative is re-checked against Layer A.

As a dry run of the code, applying the rules to 2026 (a season already seen,
so this is not evidence) gives:

- rule M keeps B1 on: −2.9 bits after Round 12;
- rule E would replace B1 with `expected_only` and would not keep B1 against Layer A.

The rules were written after the Phase 2 held-out results were known; that is
why they are judged on 2027 only.

## Run

```bash
Rscript scripts/model_v2/eval/shadow_2027.R production       # writes v2_production.json
Rscript scripts/model_v2/eval/shadow_2027.R run 2027          # every shadow config, walk-forward
Rscript scripts/model_v2/eval/shadow_2027.R decide 2027       # rules M and E
```

The shadow runs need the 2027 player stats and lineups in the cache
(`data/player_stats.R 2027 2027`), and `matches.parquet` refreshed. Outputs go
to `data_files/model_v2/shadow/`.
