# scripts/model_v2/eval/shadow_2027.R
#
# The v2 production configuration and the pre-registered 2027 shadow
# experiment (docs/model-v2/phase2-preregistration-2027.md). Written on
# 16 December 2026, after Phase 2 and before any 2027 game. Nothing here is
# tuned: every value is fixed now, from the Phase 2 tunings (2013-2016).
#
#   v2_production_params()  what ships before Round 1: Layer A (p1c_final, form
#                           off, walk-forward width) + B1 named lineups, falling
#                           back per game to the expected lineup, then Layer A
#   SHADOW_2027             the alternatives run alongside it all season
#   shadow_midseason()      rule M: switch Layer B off mid-season?
#   shadow_end_of_season()  rule E: does an alternative replace B1 for 2028?
#   run_shadow(seasons)     walk-forward runs of every shadow config
#
# Run: Rscript scripts/model_v2/eval/shadow_2027.R [production | run <season> | decide <season>]

source(here::here("scripts", "model_v2", "eval", "run_shots_backtest.R"))
source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))

V2_PRODUCTION_JSON <- v2_data_dir("tuning", "v2_production.json")
SHADOW_DIR <- v2_data_dir("shadow")

# Production: the Phase 2 chain run (p2_prod), resolved to one parameter list.
v2_production_params <- function() {
  r <- p2_rules()
  modifyList(tuned_params(r$b1_config),
             c(list(beta_lu_exp = if (r$level2) tuned_params("p2_b1_exp")$beta_lu_exp else 0), WF10))
}

# Shadow configurations, fixed now. Each is a list(params = function(), b2 = ...).
SHADOW_2027 <- list(
  layer_a       = list(desc = "Layer A only (p2_a): the no-lineup reference",
                       params = function() modifyList(v2_production_params(), list(lineup = "none"))),
  b1_prod       = list(desc = "production: B1 named, fallback expected, then none",
                       params = function() v2_production_params()),
  b1_half       = list(desc = "B1 with beta halved (0.5 x 0.253)",
                       params = function() { p <- v2_production_params(); p$beta_lu <- 0.5 * p$beta_lu; p }),
  b1_exp_beta   = list(desc = "named lineups with the expected level's beta (0.103) for every game",
                       params = function() { p <- v2_production_params(); p$beta_lu <- p$beta_lu_exp; p }),
  b1_cap12      = list(desc = "B1 with |L_home - L_away| capped at 12 rating points",
                       params = function() modifyList(v2_production_params(), list(lu_cap = 12))),
  expected_only = list(desc = "level (ii) only: last game's 22 with beta 0.103, never the named team",
                       params = function() modifyList(v2_production_params(), list(lineup = "expected"))),
  b2_noint      = list(desc = "B2 glmnet residual layer on Layer A, no intercept (hyper-parameters from Phase 2)",
                       params = function() modifyList(v2_production_params(), list(lineup = "none")),
                       b2 = TRUE)
)

# ── Decision rules (pre-registered) ──────────────────────────────────────────
# Per-game log loss from the harness rows of the season being shadowed;
# gains bootstrapped by round (boot_ll_gain(): B = 5000, seed 2027, 10% / 90%
# quantiles of the resampled mean gain).
SHADOW_MID_ROUND <- 12      # rule M is applied once, after this round's games
SHADOW_MID_MIN_BITS <- -5   # and needs B1 to trail Layer A by more than this many bits

shadow_rows <- function(cfg, season) {
  read_cache(file.path(SHADOW_DIR, sprintf("%s_%d.parquet", cfg, season))) %>%
    mutate(ll = log_loss(prob_home, result), round_key = paste(season, round_number))
}

# Rule M (mid-season): after round SHADOW_MID_ROUND, Layer B is switched off
# for the rest of the season (lineup = "none", which is Layer A exactly) if
# B1 trails Layer A by more than 5 bits AND the 90% upper bound of its
# per-game log-loss gain is below 0. Otherwise it stays on.
shadow_midseason <- function(season = 2027, upto_round = SHADOW_MID_ROUND) {
  b <- shadow_rows("b1_prod", season) %>% filter(round_number <= upto_round, !is_final)
  a <- shadow_rows("layer_a", season) %>% filter(round_number <= upto_round, !is_final)
  g <- boot_ll_gain(b, a)
  list(gain = g, switch_off = g$gain_bits < SHADOW_MID_MIN_BITS && g$hi < 0)
}

# Rule E (end of season): an alternative replaces B1 for the next season if
# its per-game log-loss gain over b1_prod across the season (finals
# included) has a 90% lower bound above 0 (the Phase 2 rule). If several
# pass, the largest mean gain. If none pass, B1 stays. Separately, B1 itself
# stays on only if its gain over layer_a has a lower bound above -0.005
# nats a game (about -3 bits a season); if not, the next season starts with
# Layer A and the passing alternative, if any, is re-checked against Layer A.
shadow_end_of_season <- function(season = 2027) {
  b1 <- shadow_rows("b1_prod", season)
  alts <- setdiff(names(SHADOW_2027), c("b1_prod", "layer_a"))
  have <- alts[file.exists(file.path(SHADOW_DIR, sprintf("%s_%d.parquet", alts, season)))]
  gains <- lapply(setNames(have, have), function(cfg) boot_ll_gain(shadow_rows(cfg, season), b1))
  pass <- names(gains)[vapply(gains, `[[`, TRUE, "adopt")]
  best <- if (length(pass)) pass[which.max(vapply(gains[pass], `[[`, 0, "gain"))] else "b1_prod"
  b1_vs_a <- boot_ll_gain(b1, shadow_rows("layer_a", season))
  list(gains = gains, replaces_b1 = best, b1_vs_layer_a = b1_vs_a, b1_kept = b1_vs_a$lo > -0.005)
}

# ── Runs ─────────────────────────────────────────────────────────────────────
run_shadow <- function(seasons = 2027, configs = names(SHADOW_2027)) {
  matches <- read_cache(v2_data_dir("matches.parquet"))
  travel_lu <- add_lineups(load_travel())
  dir.create(SHADOW_DIR, showWarnings = FALSE, recursive = TRUE)
  for (cfg in configs) {
    sc <- SHADOW_2027[[cfg]]
    mod <- if (isTRUE(sc$b2)) {
      source(here::here("scripts", "model_v2", "eval", "models", "lineup_ml.R"))
      j <- jsonlite::read_json(P2_B2_JSON, simplifyVector = TRUE)
      b2_model(sc$params(), "glmnet", j$glmnet$best, travel_lu, j$lu_n, name = cfg, intercept = FALSE)
    } else shots_ratings_model(sc$params(), name = cfg, travel = travel_lu)
    for (s in seasons) {
      out <- walk_forward(mod, matches, seasons = s, mode = "round", verbose = FALSE) %>%
        select(-any_of("score_samples"))
      write_cache(out, file.path(SHADOW_DIR, sprintf("%s_%d.parquet", cfg, s)))
      message(cfg, " ", s, ": ", round(sum(out$bits), 1), " bits, MAE ", round(mean(out$abs_err), 2))
    }
  }
}

if (sys.nframe() == 0) {
  a <- commandArgs(trailingOnly = TRUE)
  if (!length(a) || a[1] == "production") {
    p <- v2_production_params()
    jsonlite::write_json(list(params = p, written = "2026-12-16", source = "p2_prod (phase2-layer-b.md §11)"),
                         V2_PRODUCTION_JSON, auto_unbox = TRUE, pretty = TRUE, digits = 8)
    str(p[c("lineup", "beta_lu", "beta_lu_exp", "lu_n", "lu_cap", "fast", "width_wf")])
  } else if (a[1] == "run") run_shadow(as.integer(a[2]))
  else if (a[1] == "decide") { str(shadow_midseason(as.integer(a[2]))); str(shadow_end_of_season(as.integer(a[2]))) }
}
