# scripts/model_v2/eval/tune_shots.R
#
# Tune the shots-ratings model on walk-forward (by round) log loss over
# 2000-2016 only. 2017-2026 are never looked at here.
#
# Run: Rscript scripts/model_v2/eval/tune_shots.R <config> [<config> ...]
# Configs: main, venue_v1, venue_both, points, no_conv, team_conv, combined, adaptive_hga
# Phase 1b: vpv_venue, vpv_state, vpv_venue_state, totals, tails_gamma,
#   tails_invgamma, dist_normal, dist_gamma, dist_invgamma, vpv_mae, vpv_team,
#   then (in order) p1b_totals -> p1b_final -> p1b_sims
#   (see PHASE1B_CONFIGS below)
# Writes data_files/model_v2/tuning/shots_<config>.json with the tuned
# parameters, the 2000-2016 objective and the optimiser's report.
#
# A config can start from another config's tuned parameters (`base`): those
# are fixed unless re-listed in `tune`, and they are the starting values of
# any parameter that is re-tuned. `objective` is "log_loss" (default) or
# "score_rmse" (walk-forward RMSE of each team's predicted score, points:
# the harness's score_rmse), which is what the totals parameters are tuned
# on.
#
# Uses the analytic (normal) probability from sr_fast_backtest(), which has
# the same mean and variance as the simulator; the harness runs then use the
# simulator with these parameters.

source(here::here("scripts", "model_v2", "eval", "harness.R"))
source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))

TUNE_SEASONS <- 2000:2016

# name = list(fixed = <params>, tune = list(param = c(start, lower, upper)))
shot_tuning <- list(
  k = c(0.10, 0.02, 0.30), carry = c(0.70, 0.30, 1.00),
  expansion = c(3, 0, 8), mu_alpha = c(0.01, 0.001, 0.05),
  var_scale = c(1, 0.7, 1.6), k_final = c(1, 0, 2.5)
)
travel_tuning <- list(hga = c(1.5, -2, 5), b_km = c(0, -2, 2),
                      b_tz = c(0, -2, 2), b_rest = c(0, -0.5, 0.5))

TUNE_CONFIGS <- list(
  main       = list(fixed = list(venue = "travel"),
                    tune = c(shot_tuning, travel_tuning)),
  venue_v1   = list(fixed = list(venue = "v1"),
                    tune = c(shot_tuning, list(hga = c(0.5, -2, 5), v_exp = c(1, 0, 4)))),
  venue_both = list(fixed = list(venue = "both"),
                    tune = c(shot_tuning, travel_tuning, list(v_exp = c(0.5, 0, 4)))),
  no_conv    = list(fixed = list(venue = "travel", conv_layer = FALSE),
                    tune = c(shot_tuning, travel_tuning)),
  team_conv  = list(fixed = list(venue = "travel"),
                    tune = c(shot_tuning, travel_tuning,
                             list(conv_team_w = c(0.3, 0, 1),
                                  conv_team_alpha = c(0.02, 0.002, 0.1)))),
  # venue (a)+(b) with team-level conversion: added after the single-change
  # configs, still tuned on 2000-2016 only.
  combined   = list(fixed = list(venue = "both"),
                    tune = c(shot_tuning, travel_tuning,
                             list(v_exp = c(0.8, 0, 4), conv_team_w = c(0.5, 0, 1),
                                  conv_team_alpha = c(0.03, 0.002, 0.1)))),
  # combined + an adaptive (drifting) home advantage, added after the
  # combined run showed a constant home term over-rates home teams from 2012.
  # Tuning sets hga_alpha to 0: it doesn't help on 2000-2016.
  adaptive_hga = list(fixed = list(venue = "both"),
                    tune = c(shot_tuning, travel_tuning,
                             list(v_exp = c(0.87, 0, 4), conv_team_w = c(0.65, 0, 1),
                                  conv_team_alpha = c(0.028, 0.002, 0.1),
                                  hga_alpha = c(0.002, 0, 0.02)))),
  points     = list(fixed = list(venue = "travel", unit = "points"),
                    tune = list(k = c(0.10, 0.02, 0.30), carry = c(0.70, 0.30, 1.00),
                                expansion = c(10, 0, 30), mu_alpha = c(0.01, 0.001, 0.05),
                                var_scale = c(0.8, 0.4, 1.6), k_final = c(1, 0, 2.5),
                                hga = c(5, -8, 18), b_km = c(0, -8, 8),
                                b_tz = c(0, -8, 8), b_rest = c(0, -2, 2)))
)

# ── Phase 1b configs (venue values, totals, tails) ──────────────────────────
# All tuned on 2000-2016 only, with nothing from 2017-2026 used for tuning
# or for choosing between configs.
vpv_tuning <- list(vpv_w = c(0.15, 0, 1), vpv_n0 = c(10, 0.5, 60),
                   vpv_decay = c(0.8, 0.3, 1))
combined_tune <- TUNE_CONFIGS$combined$tune
totals_tuning <- list(mu_alpha = c(0.0014, 0.0002, 0.05), mu_reset = c(0.3, 0, 1),
                      conv_alpha = c(0.005, 0.0005, 0.05))
tails_tuning <- function(start_shape) list(var_scale = c(1, 0.6, 1.6),
                                          tail_shape = c(start_shape, 1.2, 60))

PHASE1B_CONFIGS <- list(
  # 1. Venue Performance Values on top of combined: every log-loss
  #    parameter re-tuned jointly with the VPV's weight, shrinkage and decay.
  vpv_venue       = list(base = "combined", fixed = list(vpv = "venue"),
                         tune = c(combined_tune, vpv_tuning)),
  vpv_state       = list(base = "combined", fixed = list(vpv = "state"),
                         tune = c(combined_tune, vpv_tuning)),
  vpv_venue_state = list(base = "combined", fixed = list(vpv = "venue_state"),
                         tune = c(combined_tune, vpv_tuning)),
  # Added after the held-out bias tables had been seen (Carlton +6 and
  # Geelong -6 in both windows, untouched by any ground-keyed VPV): values
  # keyed on the nominal home / away label (per-team home advantage and
  # away penalty). Reported as a flagged variant; not part of choose_vpv().
  vpv_home_away   = list(base = "vpv_state", fixed = list(vpv = "home_away"),
                         tune = c(combined_tune, vpv_tuning)),
  # Diagnostic, added after vpv_state came out best with fast decay and
  # almost no shrinkage: one value per team for every venue (pure residual
  # "form", no venue in it), to see how much of the VPV gain is venue-specific.
  # Not a candidate for the final config. Starts from vpv_state's values (a
  # start from combined's stalls at vpv_w ~ 0.15, n0 ~ 10).
  vpv_team        = list(base = "vpv_state", fixed = list(vpv = "team"),
                         tune = c(combined_tune, vpv_tuning)),
  # 1b. Sensitivity, added after the log-loss tunings above set vpv_w to ~0
  #     (before any VPV run was scored on 2017-2026): per-venue VPVs (the
  #     MoS form) with only their own three parameters tuned on 2000-2016
  #     walk-forward margin MAE, everything else as combined.
  vpv_mae         = list(base = "combined", objective = "margin_mae",
                         fixed = list(vpv = "venue"),
                         tune = list(vpv_w = c(0.2, 0, 1), vpv_n0 = c(12, 0.5, 60),
                                     vpv_decay = c(0.8, 0.3, 1))),
  # 2. Totals on combined: only the scoring-level parameters, on score RMSE.
  totals          = list(base = "combined", objective = "score_rmse",
                         tune = totals_tuning),
  # 3. Fat-tailed margins on combined: var_scale and the mixture shape only.
  tails_gamma     = list(base = "combined", fixed = list(tail_mix = "gamma"),
                         tune = tails_tuning(4)),
  tails_invgamma  = list(base = "combined", fixed = list(tail_mix = "invgamma"),
                         tune = tails_tuning(6)),
  # 3b. The same, tuned on the log density of the actual score pair instead
  #     (the whole distribution, not just P(win)); var_scale alone is the
  #     no-mixture reference. These pick the distribution for the sims.
  dist_normal     = list(base = "combined", objective = "score_logdens",
                         tune = list(var_scale = c(1, 0.6, 1.6))),
  dist_gamma      = list(base = "combined", objective = "score_logdens",
                         fixed = list(tail_mix = "gamma"), tune = tails_tuning(4)),
  dist_invgamma   = list(base = "combined", objective = "score_logdens",
                         fixed = list(tail_mix = "invgamma"), tune = tails_tuning(6)),
  # Final, in order: the best VPV grouping (chosen on 2000-2016 log loss
  # among vpv_venue / vpv_state / vpv_venue_state), then its totals on score
  # RMSE, then every log-loss parameter re-tuned with the totals fixed and
  # the tail mixture chosen in step 3 (also on 2000-2016 log loss).
  # p1b_totals' base is filled in by choose_vpv().
  p1b_totals      = list(base = NA, objective = "score_rmse",
                         tune = totals_tuning),
  p1b_final       = list(base = "p1b_totals", fixed = list(tail_mix = NA),
                         tune = c(combined_tune[setdiff(names(combined_tune), "mu_alpha")],
                                  vpv_tuning, list(tail_shape = c(6, 1.2, 60)))),
  # The simulation distribution for Phase 3: p1b_final's means, with the
  # width (and the tail mixture, if step 3b adopts one) tuned on the score
  # log density over 2000-2016.
  p1b_sims        = list(base = "p1b_final", objective = "score_logdens",
                         fixed = list(tail_mix = NA),
                         tune = list(var_scale = c(1.09, 0.6, 1.6), tail_shape = c(35, 1.2, 60)))
)
TUNE_CONFIGS <- c(TUNE_CONFIGS, PHASE1B_CONFIGS)

# 3c. One coherent distribution, added after the 2000-2016 diagnostics
# showed why log loss and the score density want different widths: the
# actual margin regresses on the predicted one with slope 1.07 there, so the
# narrow var_scale (0.84) sharpens P(win) to make up for slightly compressed
# means. Here the location is fixed instead (`stretch`, tuned on log loss)
# and the width is tuned on the score density, alternating until both stop
# moving. Rule set before any run on 2017-2026: this replaces p1b_final as
# the recommended backbone if its 2000-2016 log loss is within 0.0001 of
# p1b_final's.
ALTERNATING_CONFIGS <- list(
  p1b_coherent = list(base = "p1b_final", rounds = 4,
                      steps = list(list(objective = "log_loss", tune = list(stretch = c(1.07, 0.9, 1.3))),
                                   list(objective = "score_logdens",
                                        tune = list(var_scale = c(1.09, 0.6, 1.6)))))
)

tune_alternating <- function(config, prep) {
  cfg <- ALTERNATING_CONFIGS[[config]]
  pars <- tuned_params(cfg$base)
  t0 <- Sys.time(); hist <- list()
  for (r in seq_len(cfg$rounds)) for (st in cfg$steps) {
    nm <- names(st$tune); b <- st$tune[[1]]
    fobj <- switch(st$objective, log_loss = sr_fast_loss, score_logdens = sr_fast_logdens)
    start <- pars[[nm]] %||% b[1]
    o <- optimize(function(x) fobj(prep, modifyList(pars, setNames(list(x), nm)), TUNE_SEASONS),
                  c(b[2], b[3]), tol = 1e-4)
    pars[[nm]] <- o$minimum
    hist[[length(hist) + 1]] <- tibble(round = r, param = nm, value = o$minimum,
                                       objective = st$objective, value_obj = o$objective)
  }
  tuned <- lapply(cfg$steps, function(st) pars[[names(st$tune)]])
  names(tuned) <- vapply(cfg$steps, function(st) names(st$tune), "")
  list(config = config, base = cfg$base, fixed = pars[setdiff(names(pars), names(tuned))],
       tuned = tuned, objective = "alternating: stretch on log_loss, var_scale on score_logdens",
       objective_value = sr_fast_loss(prep, pars, TUNE_SEASONS),
       log_loss = sr_fast_loss(prep, pars, TUNE_SEASONS),
       score_rmse = sr_fast_rmse(prep, pars, TUNE_SEASONS),
       score_logdens = sr_fast_logdens(prep, pars, TUNE_SEASONS),
       margin_mae = sr_fast_mae(prep, pars, TUNE_SEASONS),
       history = bind_rows(hist),
       minutes = as.numeric(difftime(Sys.time(), t0, units = "mins")), evals = NA,
       seasons = range(TUNE_SEASONS))
}

# ── Phase 1c configs (Layer A backbone) ─────────────────────────────────────
# Every config starts from p1b_final and is tuned on 2000-2016 walk-forward
# only. The selection rules (choose_*() below) were written before any
# Phase 1c harness run. ADOPT_LL: a component is adopted only if it lowers
# the 2000-2016 walk-forward log loss by more than this per game (about 0.3
# nats over the window's ~3,100 games), so a nested model that the optimiser
# can always match doesn't get in on noise.
ADOPT_LL <- 1e-4
ADOPT_RMSE <- 0.01   # points, for the totals profile (score RMSE)

# p1b_final's log-loss parameter set (all but the totals parameters)
p1b_tune <- c(combined_tune[setdiff(names(combined_tune), "mu_alpha")], vpv_tuning)
loc_tune <- combined_tune[setdiff(names(combined_tune), "mu_alpha")]
fast_tuning <- list(fast_k = c(0.03, 0, 0.3), fast_decay = c(0.8, 0.3, 1),
                    fast_carry = c(0.3, 0, 1))
hga_drift_tuning <- list(hga_alpha = c(0.001, 0, 0.02), hga_reset = c(0.3, 0, 1))
hga_scale_tuning <- list(hga_scale_alpha = c(0.0005, 0, 0.01), hga_scale_reset = c(0.3, 0, 1))
rest_tuning <- list(b_rest = c(-0.08, -0.5, 0.5))
rest_terms <- list(b_short = c(0, -2, 2), b_bye = c(0, -2, 2), b_cum = c(0, -2, 2),
                   b_short_travel = c(0, -2, 2))
month_tuning <- list(mu_m3 = c(0, -4, 4), mu_m4 = c(0, -4, 4), mu_m5 = c(0, -4, 4),
                     mu_m7 = c(0, -4, 4), mu_m8 = c(0, -4, 4), mu_m9 = c(0, -4, 4))

PHASE1C_CONFIGS <- list(
  # 1. Two-timescale ratings: a fast "form" component next to the slow
  #    attack/defence ratings, in place of vpv_state (form, form_margin) or
  #    alongside it (form_vpv, whose mode is the better of the first two).
  form        = list(base = "p1b_final", fixed = list(vpv = "none", fast = "attdef"),
                     tune = c(loc_tune, fast_tuning)),
  form_margin = list(base = "p1b_final", fixed = list(vpv = "none", fast = "margin"),
                     tune = c(loc_tune, fast_tuning)),
  form_vpv    = list(base = "p1b_final", fixed = list(fast = NA),
                     tune = c(p1b_tune, fast_tuning)),
  # 2. Time-varying league home advantage: per-game learning rate plus a
  #    season reset toward last season's observed home edge (additive), or
  #    the same on a multiplier of the whole venue term (scale).
  hga_drift   = list(base = "p1b_final", tune = c(p1b_tune, hga_drift_tuning)),
  hga_scale   = list(base = "p1b_final", tune = c(p1b_tune, hga_scale_tuning)),
  # 3. Rest / fatigue, pre-specified from rest_analysis.R (2000-2016 only):
  #    only the rest coefficients are tuned, the rest of p1b_final is fixed.
  rest_short  = list(base = "p1b_final", tune = c(rest_tuning, rest_terms["b_short"])),
  rest_bye    = list(base = "p1b_final", tune = c(rest_tuning, rest_terms["b_bye"])),
  rest_cum    = list(base = "p1b_final", tune = c(rest_tuning, rest_terms["b_cum"])),
  rest_travel = list(base = "p1b_final", tune = c(rest_tuning, rest_terms["b_short_travel"])),
  rest_all    = list(base = "p1b_final", tune = c(rest_tuning, rest_terms)),
  # 4. Within-season scoring: a month profile of mu (June = 0), tuned with
  #    the totals parameters on score RMSE.
  totals_month = list(base = "p1b_final", objective = "score_rmse",
                      fixed = list(mu_season = "month"),
                      tune = c(totals_tuning, month_tuning)),
  # Final, in order: the adopted location components together (log loss),
  # then the totals (score RMSE), then the log-loss parameters again with
  # the totals fixed, then the sims width (score log density). Modes and
  # tuning lists are filled in by resolve_1c() from the choose_*() rules.
  p1c_loc     = list(base = "p1b_final", fixed = list(), tune = list()),
  p1c_totals  = list(base = "p1c_loc", objective = "score_rmse", fixed = list(), tune = totals_tuning),
  p1c_final   = list(base = "p1c_totals", fixed = list(), tune = list()),
  p1c_sims    = list(base = "p1c_final", objective = "score_logdens",
                     tune = list(var_scale = c(1.09, 0.6, 1.6)))
)
TUNE_CONFIGS <- c(TUNE_CONFIGS, PHASE1C_CONFIGS)

# ── Phase 2 configs (Layer B: lineups) ───────────────────────────────────────
# Tuned on walk-forward 2013-2016 only (2012 is burn-in for player values),
# on top of p1c_final. Everything below, configs and the selection rules
# choose_*_2(), was written before any Phase 2 harness run. Lineup columns
# come from models/lineups.R (player-value parameters from
# eval/lineup_analysis.R, 2012-2016). B1 adds beta_lu x (L_home - L_away)
# shots to the venue term at prediction time.
#   p2_n4 / p2_n8 / p2_n16  the typical-22 window: beta alone on p1c_final;
#                           the window is the one with the lowest 2013-2016
#                           log loss (choose_lu_n)
#   p2_b1_form              beta with the form parameters re-tuned jointly
#   p2_b1_noform            beta with form off (fast = "none"), the
#                           pre-specified no-form candidate
#   p2_b1_exp               the expected-lineup level (last game's 22): its
#                           own beta on the chosen B1, everything else fixed
TUNE_SEASONS_2 <- 2013:2016
LU_N_GRID <- c(4, 8, 16)
beta_tuning <- list(beta_lu = c(0.1, -0.1, 0.6))
PHASE2_CONFIGS <- list(
  p2_n4        = list(base = "p1c_final", seasons = TUNE_SEASONS_2,
                      fixed = list(lineup = "named", lu_n = 4), tune = beta_tuning),
  p2_n8        = list(base = "p1c_final", seasons = TUNE_SEASONS_2,
                      fixed = list(lineup = "named", lu_n = 8), tune = beta_tuning),
  p2_n16       = list(base = "p1c_final", seasons = TUNE_SEASONS_2,
                      fixed = list(lineup = "named", lu_n = 16), tune = beta_tuning),
  p2_b1_form   = list(base = "p1c_final", seasons = TUNE_SEASONS_2,
                      fixed = list(lineup = "named", lu_n = NA, fast = "attdef"),
                      tune = c(beta_tuning, fast_tuning)),
  p2_b1_noform = list(base = "p1c_final", seasons = TUNE_SEASONS_2,
                      fixed = list(lineup = "named", lu_n = NA, fast = "none"),
                      tune = beta_tuning),
  p2_b1_exp    = list(base = NA, seasons = TUNE_SEASONS_2,
                      fixed = list(lineup = "expected"),
                      tune = list(beta_lu_exp = c(0.05, -0.1, 0.6)))
)
TUNE_CONFIGS <- c(TUNE_CONFIGS, PHASE2_CONFIGS)

# Phase 2 selection rule (phase1c-layer-a.md §11): a component is adopted
# only if the round-block bootstrap of its per-game log-loss gain over the
# 2013-2016 tuning window has a 90% lower bound above 0. Per-game log loss
# comes from the fast walk-forward (analytic normal probability, the same
# objective the parameters were tuned on). Blocks are rounds (round_key),
# resampled with replacement, B = 5000, seed 2027; the bound is the 10%
# quantile of the resampled mean gain (one-sided 90%).
P2_STATE <- new.env()
ADOPT_BOOT_B <- 5000
ADOPT_BOOT_Q <- 0.10

p2_rows <- function(prep, params, seasons = TUNE_SEASONS_2) {
  b <- sr_fast_backtest(prep, params, seasons)
  pr <- pmin(pmax(b$prob, 1e-9), 1 - 1e-9)
  b %>% mutate(ll = -(result * log(pr) + (1 - result) * log(1 - pr)))
}

# Gain of `a` over `b` (positive = a better), per game, bootstrapped by round.
boot_ll_gain <- function(a, b, B = ADOPT_BOOT_B, q = ADOPT_BOOT_Q, seed = 2027) {
  d <- inner_join(a %>% select(game_id, round_key, ll_a = ll), b %>% select(game_id, ll_b = ll),
                  by = "game_id") %>% mutate(g = ll_b - ll_a)
  blk <- d %>% group_by(round_key) %>% summarise(g = sum(g), n = n(), .groups = "drop")
  set.seed(seed)
  bs <- replicate(B, { i <- sample.int(nrow(blk), replace = TRUE); sum(blk$g[i]) / sum(blk$n[i]) })
  list(games = nrow(d), gain = mean(d$g), lo = unname(quantile(bs, q)), hi = unname(quantile(bs, 1 - q)),
       gain_bits = sum(d$g) / log(2), adopt = unname(quantile(bs, q)) > 0)
}

# Typical-22 window: the lowest 2013-2016 log loss among p2_n4/8/16.
choose_lu_n <- function() as.numeric(sub("^p2_n", "", best_tuned(paste0("p2_n", LU_N_GRID))))

# Layer A candidates: p1c_final as tuned, or with form off.
layer_a_params <- function(form) {
  p <- tuned_params("p1c_final")
  if (!form) p$fast <- "none"
  p
}

# Rule F (form), decided separately with and without lineups:
#   with lineups:    p2_b1_form over p2_b1_noform
#   without lineups: p1c_final over p1c_final with fast = "none"
# Form is kept only if the bootstrap rule adopts it.
choose_form_2 <- function(prep) {
  bl <- boot_ll_gain(p2_rows(prep, tuned_params("p2_b1_form")), p2_rows(prep, tuned_params("p2_b1_noform")))
  ba <- boot_ll_gain(p2_rows(prep, layer_a_params(TRUE)), p2_rows(prep, layer_a_params(FALSE)))
  list(b1_form = bl$adopt, a_form = ba$adopt, boot_b1 = bl, boot_a = ba,
       b1_config = if (bl$adopt) "p2_b1_form" else "p2_b1_noform")
}

# Rule L (B1): the chosen B1 over the chosen Layer A (each with its own form
# decision). Rule levels: the expected level (ii) is used only if its
# 2013-2016 log loss is no worse than level (iii); level (iii) uses the B1
# backbone with no lineup term only if it is no worse than Layer A,
# otherwise Layer A itself.
choose_b1 <- function(prep, fo = choose_form_2(prep)) {
  b1 <- tuned_params(fo$b1_config)
  a <- layer_a_params(fo$a_form)
  rb <- p2_rows(prep, b1); ra <- p2_rows(prep, a)
  bt <- boot_ll_gain(rb, ra)
  none <- p2_rows(prep, modifyList(b1, list(lineup = "none")))
  ll <- function(r) mean(r$ll)
  ex <- if (file.exists(v2_data_dir("tuning", "shots_p2_b1_exp.json"))) p2_rows(prep, tuned_params("p2_b1_exp")) else NULL
  lvl3 <- if (ll(none) <= ll(ra)) "b1_backbone" else "layer_a"
  ll3 <- if (lvl3 == "b1_backbone") ll(none) else ll(ra)
  list(adopt = bt$adopt, boot = bt, b1_config = fo$b1_config, a_form = fo$a_form,
       ll = c(b1_named = ll(rb), b1_expected = if (is.null(ex)) NA else ll(ex),
              b1_none = ll(none), layer_a = ll(ra)),
       level3 = lvl3, level2 = !is.null(ex) && ll(ex) <= ll3)
}

tuned_loss <- function(cfg, what = "log_loss") {
  j <- jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", cfg, ".json")))
  j[[what]]
}

# Rule 1: the better form mode (2000-2016 log loss) is adopted if it beats
# p1b_final by ADOPT_LL; it replaces vpv_state unless keeping vpv_state as
# well (form_vpv) is better by ADOPT_LL.
choose_form <- function() {
  best <- best_tuned(c("form", "form_margin"))
  mode <- if (best == "form") "attdef" else "margin"
  if (!file.exists(v2_data_dir("tuning", "shots_form_vpv.json")))
    return(list(adopt = NA, mode = mode, keep_vpv = NA, config = best))
  adopt <- min(tuned_loss(best), tuned_loss("form_vpv")) < tuned_loss("p1b_final") - ADOPT_LL
  keep_vpv <- tuned_loss("form_vpv") < tuned_loss(best) - ADOPT_LL
  list(adopt = adopt, mode = mode, keep_vpv = keep_vpv,
       config = if (keep_vpv) "form_vpv" else best)
}
# Rule 2: the better home-advantage variant, if it beats p1b_final by ADOPT_LL.
choose_hga <- function() {
  best <- best_tuned(c("hga_drift", "hga_scale"))
  list(adopt = tuned_loss(best) < tuned_loss("p1b_final") - ADOPT_LL, config = best)
}
# Rule 3: the best rest variant, if it beats p1b_final by ADOPT_LL.
choose_rest <- function() {
  best <- best_tuned(c("rest_short", "rest_bye", "rest_cum", "rest_travel", "rest_all"))
  list(adopt = tuned_loss(best) < tuned_loss("p1b_final") - ADOPT_LL, config = best)
}
# Rule 4: the month profile, if it lowers p1b_final's 2000-2016 score RMSE
# by ADOPT_RMSE points.
choose_totals <- function() {
  list(adopt = tuned_loss("totals_month", "score_rmse") <
         tuned_loss("p1b_final", "score_rmse") - ADOPT_RMSE, config = "totals_month")
}
# Rule 5: the trailing window for the walk-forward width, by 2000-2016 mean
# score log density on p1b_final (L in 3, 5, 10 seasons). It is reported
# next to the fixed width (p1b_sims, 1.095); whether it replaces it is
# judged on 2000-2016 score log density too.
WIDTH_WINDOWS <- c(3, 5, 10)
choose_width <- function(prep, base = "p1b_final") {
  p <- tuned_params(base)
  ld <- vapply(WIDTH_WINDOWS, function(L) sr_fast_logdens(prep, modifyList(p, list(width_wf = L)),
                                                          TUNE_SEASONS), 0)
  fixed <- sr_fast_logdens(prep, tuned_params(sub("final$", "sims", base)), TUNE_SEASONS)
  list(window = WIDTH_WINDOWS[which.min(ld)], logdens = as.list(setNames(ld, WIDTH_WINDOWS)),
       fixed_logdens = fixed, adopt = min(ld) < fixed)
}

# Fill in the Phase 1c chain from the rules. Each adopted component brings
# its mode and its own tuned values (as starting points) and parameters.
resolve_1c <- function(config, cfg) {
  if (identical(config, "form_vpv")) cfg$fixed$fast <- choose_form()$mode
  if (config %in% c("p1c_loc", "p1c_final")) {
    fo <- choose_form(); hg <- choose_hga(); re <- choose_rest()
    fixed <- list(); tune <- if (isTRUE(fo$adopt) && !fo$keep_vpv) loc_tune else p1b_tune
    if (isTRUE(fo$adopt)) {
      fp <- tuned_params(fo$config)
      fixed <- c(fixed, list(fast = fp$fast, vpv = fp$vpv))
      ft <- fast_tuning
      for (nm in names(ft)) ft[[nm]][1] <- fp[[nm]]
      tune <- c(tune, ft)
      if (!fo$keep_vpv) fixed$vpv <- "none"
    }
    if (isTRUE(hg$adopt)) {
      hp <- tuned_params(hg$config)
      ht <- if (hg$config == "hga_drift") hga_drift_tuning else hga_scale_tuning
      for (nm in names(ht)) ht[[nm]][1] <- hp[[nm]]
      tune <- c(tune, ht)
    }
    if (isTRUE(re$adopt)) {
      rp <- tuned_params(re$config)
      rt <- TUNE_CONFIGS[[re$config]]$tune
      for (nm in names(rt)) rt[[nm]][1] <- rp[[nm]]
      tune <- c(tune[setdiff(names(tune), names(rt))], rt)
    }
    # p1c_loc starts each component from its own tuning; p1c_final from p1c_totals
    if (config == "p1c_loc") {
      start <- list()
      if (isTRUE(fo$adopt)) start <- c(start, tuned_params(fo$config)[names(fast_tuning)])
      if (isTRUE(hg$adopt)) start <- c(start, tuned_params(hg$config)[names(if (hg$config == "hga_drift")
        hga_drift_tuning else hga_scale_tuning)])
      if (isTRUE(re$adopt)) start <- c(start, tuned_params(re$config)[names(TUNE_CONFIGS[[re$config]]$tune)])
      fixed <- c(fixed, start)
    }
    cfg$fixed <- modifyList(cfg$fixed %||% list(), fixed)
    cfg$tune <- tune
  }
  if (identical(config, "p1c_totals") && isTRUE(choose_totals()$adopt)) {
    tp <- tuned_params("totals_month")
    mt <- month_tuning
    for (nm in names(mt)) mt[[nm]][1] <- tp[[nm]]
    cfg$fixed$mu_season <- "month"
    cfg$tune <- c(cfg$tune, mt)
  }
  cfg
}

# The choices made on 2000-2016 tuning loss (never on test seasons).
best_tuned <- function(configs) {
  l <- vapply(configs, function(cfg) {
    path <- v2_data_dir("tuning", paste0("shots_", cfg, ".json"))
    if (!file.exists(path)) return(NA_real_)
    jsonlite::read_json(path)$objective_value %||% jsonlite::read_json(path)$log_loss
  }, 0)
  if (all(is.na(l))) stop("tune ", paste(configs, collapse = ", "), " first")
  names(which.min(l))
}
choose_vpv <- function() sub("^vpv_", "", best_tuned(c("vpv_venue", "vpv_state", "vpv_venue_state")))
choose_tail <- function() {
  tl <- best_tuned(c("tails_gamma", "tails_invgamma"))
  # a mixture is only adopted if it beats combined's tuning loss
  if (jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", tl, ".json")))$log_loss >=
      jsonlite::read_json(v2_data_dir("tuning", "shots_combined.json"))$log_loss) return("none")
  sub("^tails_", "", tl)
}

# Step 3b: a mixture is adopted for the sims only if it beats the plain
# (width-tuned) distribution's 2000-2016 score log density by more than
# 0.001 nats a game (~3 nats over the window). Set before the 3b harness
# runs were looked at; the fast-path tunings were already known (gain
# ~0.0001).
choose_dist <- function() {
  ld <- function(cfg) jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", cfg, ".json")))$objective_value
  mix <- best_tuned(c("dist_gamma", "dist_invgamma"))
  if (ld("dist_normal") - ld(mix) > 0.001) sub("^dist_", "", mix) else "none"
}

resolve_config <- function(config) {
  cfg <- TUNE_CONFIGS[[config]]
  if (config %in% names(PHASE1C_CONFIGS)) cfg <- resolve_1c(config, cfg)
  if (config %in% names(PHASE2_CONFIGS)) {
    if (identical(cfg$fixed$lu_n, NA)) cfg$fixed$lu_n <- choose_lu_n()
    if (identical(config, "p2_b1_exp")) cfg$base <- P2_STATE$b1_config %||% stop("run choose_form_2 first")
  }
  if (identical(config, "p1b_totals")) cfg$base <- paste0("vpv_", choose_vpv())
  if (identical(config, "p1b_final")) {
    cfg$fixed$tail_mix <- choose_tail()
    if (cfg$fixed$tail_mix == "none") cfg$tune$tail_shape <- NULL
    else {
      # start the shape from the step-3 tuning of that mixture
      tp <- tuned_params(paste0("tails_", cfg$fixed$tail_mix))
      cfg$tune$tail_shape[1] <- tp$tail_shape
    }
  }
  if (identical(config, "p1b_sims")) {
    cfg$fixed$tail_mix <- choose_dist()
    if (cfg$fixed$tail_mix == "none") cfg$tune$tail_shape <- NULL
  }
  # base_params (a function) starts from a parameter list that isn't a tuned
  # config, e.g. the fixed production config (list adjustment, list_adjust_eval.R)
  base <- if (is.function(cfg$base_params)) cfg$base_params() else
    if (!is.null(cfg$base)) tuned_params(cfg$base) else list()
  cfg$fixed <- modifyList(base, cfg$fixed %||% list())
  # start re-tuned parameters from the base's values, inside the bounds
  for (nm in intersect(names(cfg$tune), names(base))) {
    b <- cfg$tune[[nm]]
    cfg$tune[[nm]][1] <- min(max(base[[nm]], b[2]), b[3])
  }
  cfg$objective <- cfg$objective %||% "log_loss"
  cfg
}

tune_shots <- function(config, prep, maxit = 200) {
  cfg <- resolve_config(config)
  nm <- names(cfg$tune)
  start <- vapply(cfg$tune, `[`, 0, 1)
  lo <- vapply(cfg$tune, `[`, 0, 2)
  hi <- vapply(cfg$tune, `[`, 0, 3)
  scale <- pmax(hi - lo, 1e-3)
  n_eval <- 0
  fobj <- switch(cfg$objective, log_loss = sr_fast_loss, score_rmse = sr_fast_rmse,
                 score_logdens = sr_fast_logdens, margin_mae = sr_fast_mae)
  seasons <- cfg$seasons %||% TUNE_SEASONS
  obj <- function(x) {
    n_eval <<- n_eval + 1
    pars <- modifyList(cfg$fixed, as.list(setNames(lo + x * scale, nm)))
    fobj(prep, pars, seasons)
  }
  t0 <- Sys.time()
  # Optional parallel gradient (TUNE_CORES > 1): the same bounded central
  # differences as optim's own for L-BFGS-B (step 1e-3, shortened at a
  # bound), so the path and the result are the same as the serial run.
  cores <- as.integer(Sys.getenv("TUNE_CORES", "1"))
  gr <- if (cores > 1) function(x) {
    d <- unlist(parallel::mclapply(seq_along(x), function(i) {
      e <- 1e-3
      up <- x; up[i] <- min(x[i] + e, 1); e1 <- up[i] - x[i]
      dn <- x; dn[i] <- max(x[i] - e, 0); e2 <- x[i] - dn[i]
      (obj(up) - obj(dn)) / (e1 + e2)
    }, mc.cores = cores))
    n_eval <<- n_eval + 2 * length(x)
    d
  } else NULL
  # Optimise on [0, 1]-scaled parameters with bounds.
  fit <- optim((start - lo) / scale, obj, gr = gr, method = "L-BFGS-B",
               lower = 0, upper = 1,
               control = list(maxit = maxit, factr = 1e9, ndeps = rep(1e-3, length(nm))))
  best <- setNames(lo + fit$par * scale, nm)
  fixed <- cfg$fixed[setdiff(names(cfg$fixed), nm)]
  pars <- modifyList(cfg$fixed, as.list(best))
  list(config = config, base = cfg$base, fixed = fixed, tuned = as.list(best),
       objective = cfg$objective, objective_value = fit$value,
       start_objective = obj((start - lo) / scale),
       # both objectives at the tuned parameters, 2000-2016
       log_loss = sr_fast_loss(prep, pars, seasons),
       score_rmse = sr_fast_rmse(prep, pars, seasons),
       score_logdens = sr_fast_logdens(prep, pars, seasons),
       start_loss = if (cfg$objective == "log_loss") obj((start - lo) / scale) else NA,
       evals = n_eval, convergence = fit$convergence, message = fit$message,
       minutes = as.numeric(difftime(Sys.time(), t0, units = "mins")),
       seasons = range(seasons))
}

tuned_params <- function(config) {
  path <- v2_data_dir("tuning", paste0("shots_", config, ".json"))
  if (!file.exists(path)) stop("no tuned parameters for ", config, ": run tune_shots.R")
  t <- jsonlite::read_json(path, simplifyVector = TRUE)
  modifyList(t$fixed, t$tuned)
}

if (sys.nframe() == 0) {
  configs <- commandArgs(trailingOnly = TRUE)
  if (!length(configs)) configs <- names(TUNE_CONFIGS)
  m <- read_cache(v2_data_dir("matches.parquet"))
  travel <- load_travel()
  if (any(configs %in% names(PHASE2_CONFIGS))) {
    source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))
    travel <- add_lineups(travel)
  }
  prep <- sr_prepare(m, travel)
  dir.create(v2_data_dir("tuning"), showWarnings = FALSE)
  for (cfg in configs) {
    if (cfg == "p2_b1_exp") P2_STATE$b1_config <- choose_form_2(prep)$b1_config
    res <- if (cfg %in% names(ALTERNATING_CONFIGS)) tune_alternating(cfg, prep) else tune_shots(cfg, prep)
    jsonlite::write_json(res, v2_data_dir("tuning", paste0("shots_", cfg, ".json")),
                         auto_unbox = TRUE, pretty = TRUE, digits = 8)
    cat(cfg, ":", res$objective, round(as.numeric(res$start_objective %||% res$start_loss %||% NA), 5), "->",
        round(res$objective_value %||% res$log_loss, 5),
        "in", res$evals, "evals,", round(res$minutes, 1), "min\n")
    print(unlist(res$tuned), digits = 4)
  }
}
