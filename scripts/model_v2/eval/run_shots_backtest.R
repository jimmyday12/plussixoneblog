# scripts/model_v2/eval/run_shots_backtest.R
#
# Phase 1 runner: the shots-ratings model and its ablations through the
# walk-forward harness (by round), plus the comparison with v1.
#
# Run (from the repo root):
#   Rscript scripts/model_v2/eval/run_shots_backtest.R [run ...] [report]
# Runs (default: all, then report):
#   main          tuned model, 2000-2026 (2000-2016 = tuning window)
#   venue_v1      venue term (a): v1's venue-experience log ratio
#   venue_both    (a) + (b)
#   points        ratings on points instead of scoring shots
#   no_conv       no conversion layer: shots only, fixed league conversion
#   team_conv     team-level conversion (shrunk) instead of the league mean
#   combined      venue (a)+(b) and team-level conversion  (the recommended backbone)
#   temperature   main + a logit temperature fitted on 2000-2016
#   ml_tune       tune the residual layer's hyper-parameters (2000-2016)
#   xgboost       backbone + xgboost residual layer (tidymodels)
#   glmnet        backbone + glmnet residual layer (tidymodels)
#                 (backbone: ML_BACKBONE, default "combined")
# Writes per-game backtests to data_files/model_v2/backtests/shots_<run>.parquet
# (no samples; PIT/coverage per game in shots_<run>_dist.parquet) and the
# generated tables to docs/model-v2/phase1-shots-results.md.

source(here::here("scripts", "model_v2", "eval", "harness.R"))
source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))
source(here::here("scripts", "model_v2", "eval", "tune_shots.R"))
source(here::here("scripts", "model_v2", "data", "squiggle.R"))
source(here::here("scripts", "model_v2", "eval", "report_phase1b.R"))
source(here::here("scripts", "model_v2", "eval", "report_phase1c.R"))

HELD_OUT <- 2017:2026
RECENT   <- 2021:2026
ALL      <- 2012:2026

# Backbone the residual ML layer sits on: chosen by 2000-2016 tuning loss.
ML_BACKBONE <- Sys.getenv("ML_BACKBONE", "combined")
ML_1B_JSON <- v2_data_dir("tuning", "shots_residual_ml_1b.json")    # on p1b_final
ML_1BC_JSON <- v2_data_dir("tuning", "shots_residual_ml_1bc.json")  # on p1b_coherent

RUNS <- list(
  main        = list(config = "main", seasons = 2000:2026, label = "Shots ratings"),
  venue_v1    = list(config = "venue_v1", seasons = ALL, label = "Shots, venue (a) v1 exp ratio"),
  venue_both  = list(config = "venue_both", seasons = ALL, label = "Shots, venue (a)+(b)"),
  points      = list(config = "points", seasons = ALL, label = "Points ratings"),
  no_conv     = list(config = "no_conv", seasons = ALL, label = "Shots only, fixed conversion"),
  team_conv   = list(config = "team_conv", seasons = ALL, label = "Shots, team conversion"),
  combined    = list(config = "combined", seasons = 2000:2026, label = "Shots, venue (a)+(b), team conversion")
)

# Phase 1b runs (venue values, totals, distribution). 2000-2026, so every
# run also has the 2000-2016 tuning window scored through the harness (used
# to choose the simulation distribution; never 2017-2026).
P1B_ALL <- 2000:2026
RUNS_1B <- list(
  var1          = list(config = "combined", overrides = list(var_scale = 1), seasons = P1B_ALL,
                       label = "Combined, var_scale 1"),
  vpv_venue     = list(config = "vpv_venue", seasons = P1B_ALL, label = "Combined + VPV per venue"),
  vpv_state     = list(config = "vpv_state", seasons = P1B_ALL, label = "Combined + VPV per state"),
  vpv_venue_state = list(config = "vpv_venue_state", seasons = P1B_ALL,
                         label = "Combined + VPV venue within state"),
  vpv_home_away = list(config = "vpv_home_away", seasons = P1B_ALL,
                       label = "Combined + per-team home/away values (added late)"),
  vpv_team      = list(config = "vpv_team", seasons = P1B_ALL,
                       label = "Combined + one value per team (diagnostic)"),
  vpv_mae       = list(config = "vpv_mae", seasons = P1B_ALL,
                       label = "Combined + VPV per venue, MAE-tuned (sensitivity)"),
  totals        = list(config = "totals", seasons = P1B_ALL, label = "Combined + totals (score RMSE)"),
  dist_normal   = list(config = "dist_normal", seasons = P1B_ALL,
                       label = "Combined, width tuned on score density"),
  dist_gamma    = list(config = "dist_gamma", seasons = P1B_ALL, label = "Combined, gamma mixture"),
  tcop_4        = list(config = "dist_normal", overrides = list(tail_mix = "t_copula", tail_shape = 4),
                       seasons = P1B_ALL, label = "Combined, width tuned, t copula df 4"),
  tcop_10       = list(config = "dist_normal", overrides = list(tail_mix = "t_copula", tail_shape = 10),
                       seasons = P1B_ALL, label = "Combined, width tuned, t copula df 10"),
  p1b_final     = list(config = "p1b_final", seasons = P1B_ALL, label = "Phase 1b final"),
  p1b_sims      = list(config = "p1b_sims", seasons = P1B_ALL, label = "Phase 1b final, sims width"),
  p1b_coherent  = list(config = "p1b_coherent", seasons = P1B_ALL,
                       label = "Phase 1b coherent (stretch + honest width)")
)

# Phase 1c runs (Layer A backbone). Each experiment config is its own
# harness run, 2000-2026. The width runs use p1b_final's means with the
# walk-forward var_scale (trailing L seasons); p1b_sims is the fixed-width
# reference. The p1c_no_* runs switch one adopted component off in
# p1c_final, everything else fixed (not re-tuned): an ablation, not a model.
RUNS_1C <- list(
  form         = list(config = "form", seasons = P1B_ALL, label = "p1b_final, form (att/def) instead of VPV"),
  form_margin  = list(config = "form_margin", seasons = P1B_ALL, label = "p1b_final, form (margin) instead of VPV"),
  form_vpv     = list(config = "form_vpv", seasons = P1B_ALL, label = "p1b_final + form, VPV kept"),
  hga_drift    = list(config = "hga_drift", seasons = P1B_ALL, label = "p1b_final + drifting home advantage"),
  hga_scale    = list(config = "hga_scale", seasons = P1B_ALL, label = "p1b_final + drifting venue-term scale"),
  rest_short   = list(config = "rest_short", seasons = P1B_ALL, label = "p1b_final + short break (<144h)"),
  rest_bye     = list(config = "rest_bye", seasons = P1B_ALL, label = "p1b_final + post-bye (10+ days)"),
  rest_cum     = list(config = "rest_cum", seasons = P1B_ALL, label = "p1b_final + short breaks in last 3"),
  rest_travel  = list(config = "rest_travel", seasons = P1B_ALL, label = "p1b_final + short break after interstate"),
  rest_all     = list(config = "rest_all", seasons = P1B_ALL, label = "p1b_final + all rest terms"),
  totals_month = list(config = "totals_month", seasons = P1B_ALL, label = "p1b_final + month profile of mu"),
  # Diagnostic, added after hga_drift tuned to 0 on 2000-2016 (before any
  # held-out run): a fixed strong reset (0.7, no per-game rate), the grid
  # point that removes most of the 2012-2016 home bias, to show what a
  # league-level drift does to the held-out biases and what it costs. Not a
  # candidate (worse 2000-2016 log loss and MAE).
  hga_reset_diag = list(config = "p1b_final", overrides = list(hga_reset = 0.7), seasons = P1B_ALL,
                        label = "p1b_final + home-advantage season reset 0.7 (diagnostic)"),
  width_3      = list(config = "p1b_final", overrides = list(width_wf = 3), seasons = P1B_ALL,
                      label = "p1b_final, walk-forward width (3 seasons)"),
  width_5      = list(config = "p1b_final", overrides = list(width_wf = 5), seasons = P1B_ALL,
                      label = "p1b_final, walk-forward width (5 seasons)"),
  width_10     = list(config = "p1b_final", overrides = list(width_wf = 10), seasons = P1B_ALL,
                      label = "p1b_final, walk-forward width (10 seasons)"),
  p1c_final    = list(config = "p1c_final", seasons = P1B_ALL, label = "Phase 1c final"),
  p1c_sims     = list(config = "p1c_sims", seasons = P1B_ALL, label = "Phase 1c final, sims width (fixed)"),
  p1c_sims_wf  = list(config = "p1c_final", overrides = function() list(width_wf = width_choice()$window),
                      seasons = P1B_ALL, label = "Phase 1c final, walk-forward sims width"),
  p1c_no_form  = list(config = "p1c_final", overrides = function() p1c_ablation("form"), seasons = P1B_ALL,
                      label = "Phase 1c final without form (ablation)"),
  p1c_no_hga   = list(config = "p1c_final", overrides = function() p1c_ablation("hga"), seasons = P1B_ALL,
                      label = "Phase 1c final without home-advantage drift (ablation)"),
  p1c_no_rest  = list(config = "p1c_final", overrides = function() p1c_ablation("rest"), seasons = P1B_ALL,
                      label = "Phase 1c final without the new rest terms (ablation)"),
  p1c_no_month = list(config = "p1c_final", overrides = function() p1c_ablation("month"), seasons = P1B_ALL,
                      label = "Phase 1c final without the month profile (ablation)")
)

# The walk-forward width window chosen on 2000-2016 (choose_width(), saved
# by `run_shots_backtest.R width_choice`).
WIDTH_JSON <- v2_data_dir("tuning", "shots_width_choice.json")
width_choice <- function() jsonlite::read_json(WIDTH_JSON, simplifyVector = TRUE)

# Overrides that switch one component of p1c_final off (NULL if it isn't in).
p1c_ablation <- function(what) {
  p <- tuned_params("p1c_final")
  switch(what,
    form = if (p$fast %||% "none" != "none") list(fast = "none") else NULL,
    hga = if ((p$hga_alpha %||% 0) != 0 || (p$hga_scale_alpha %||% 0) != 0 ||
              (p$hga_reset %||% 0) != 0 || (p$hga_scale_reset %||% 0) != 0)
      list(hga_alpha = 0, hga_reset = 0, hga_scale_alpha = 0, hga_scale_reset = 0) else NULL,
    rest = if (any(vapply(c("b_short", "b_bye", "b_cum", "b_short_travel"),
                          function(n) (p[[n]] %||% 0) != 0, TRUE)))
      list(b_short = 0, b_bye = 0, b_cum = 0, b_short_travel = 0) else NULL,
    month = if ((p$mu_season %||% "none") != "none") list(mu_season = "none") else NULL)
}

# Phase 2 runs (Layer B, lineups), 2012-2026 (2012 is burn-in for player
# values, 2013-2016 the tuning window). Every run uses the walk-forward
# width (width_wf = 10) for its simulations and the travel table with the
# lineup columns. Which configs they use comes from the selection rules
# (choose_form_2(), choose_b1() in tune_shots.R), saved by `p2_rules` before
# any of these runs.
P2_ALL <- 2012:2026
P2_RULES_JSON <- v2_data_dir("tuning", "shots_p2_rules.json")
P2_B2_JSON <- v2_data_dir("tuning", "shots_p2_b2.json")
p2_rules <- function() jsonlite::read_json(P2_RULES_JSON, simplifyVector = TRUE)
WF10 <- list(width_wf = 10)
RUNS_2 <- list(
  p2_a       = list(config = "p1c_final", seasons = P2_ALL,
                    overrides = function() c(if (!p2_rules()$a_form) list(fast = "none"), WF10),
                    label = "Layer A (form by rule F), walk-forward width"),
  p2_b1      = list(config = function() p2_rules()$b1_config, overrides = WF10, seasons = P2_ALL,
                    label = "Layer B1, named lineups (level i)"),
  p2_b1_exp  = list(config = "p2_b1_exp", overrides = WF10, seasons = P2_ALL,
                    label = "Layer B1, expected lineups (level ii)"),
  p2_b1_none = list(config = function() p2_rules()$b1_config, overrides = c(list(lineup = "none"), WF10),
                    seasons = P2_ALL, label = "Layer B1 backbone, no lineups (level iii)"),
  # the production chain: named, falling back per game to expected, then none
  p2_prod    = list(config = function() p2_rules()$b1_config, seasons = P2_ALL,
                    overrides = function() c(list(beta_lu_exp = if (p2_rules()$level2)
                      tuned_params("p2_b1_exp")$beta_lu_exp else 0), WF10),
                    label = "Layer B1 production chain (named > expected > none)"),
  # ablations: lineups on top of p1c_final unchanged (its form kept), by window
  p2_n4      = list(config = "p2_n4", overrides = WF10, seasons = P2_ALL, label = "p1c_final + lineups, N = 4 (ablation)"),
  p2_n8      = list(config = "p2_n8", overrides = WF10, seasons = P2_ALL, label = "p1c_final + lineups, N = 8 (ablation)"),
  p2_n16     = list(config = "p2_n16", overrides = WF10, seasons = P2_ALL, label = "p1c_final + lineups, N = 16 (ablation)")
)

all_runs <- function() c(RUNS, RUNS_1B, RUNS_1C, RUNS_2)

backtest_path <- function(run, suffix = "") {
  v2_data_dir("backtests", paste0("shots_", run, suffix, ".parquet"))
}

# Summaries of each game's simulated scores, then drop the samples.
summarise_samples <- function(scored) {
  ss <- scored$score_samples
  scored$sim_home_sd   <- vapply(ss, function(s) sd(s[, 1]), 0)
  scored$sim_away_sd   <- vapply(ss, function(s) sd(s[, 2]), 0)
  scored$sim_total_sd  <- vapply(ss, function(s) sd(s[, 1] + s[, 2]), 0)
  scored$sim_margin_sd <- vapply(ss, function(s) sd(s[, 1] - s[, 2]), 0)
  scored$sim_draw      <- vapply(ss, function(s) mean(abs(s[, 1] - s[, 2]) < 0.5), 0)
  scored$sim_cor       <- vapply(ss, function(s) cor(s[, 1], s[, 2]), 0)
  scored$sim_total     <- vapply(ss, function(s) mean(s[, 1] + s[, 2]), 0)
  # Phase 1b: proper scores of the whole distribution, from the samples.
  # CRPS = E|X - y| - E|X - X'|/2; ls_* = -log of a Gaussian-kernel density
  # (bandwidth 3 points) of the samples at the actual value, a tail-sensitive
  # score that works for every simulator (t copula included).
  tot <- scored$home_points + scored$away_points
  scored$crps_margin <- unlist(purrr::map2(ss, scored$margin, ~ crps_sample(.x[, 1] - .x[, 2], .y)))
  scored$crps_total  <- unlist(purrr::map2(ss, tot, ~ crps_sample(.x[, 1] + .x[, 2], .y)))
  scored$crps_home   <- unlist(purrr::map2(ss, scored$home_points, ~ crps_sample(.x[, 1], .y)))
  scored$crps_away   <- unlist(purrr::map2(ss, scored$away_points, ~ crps_sample(.x[, 2], .y)))
  scored$ls_margin   <- unlist(purrr::map2(ss, scored$margin, ~ kde_logscore(.x[, 1] - .x[, 2], .y)))
  scored$ls_total    <- unlist(purrr::map2(ss, tot, ~ kde_logscore(.x[, 1] + .x[, 2], .y)))
  scored$pit_total   <- unlist(purrr::map2(ss, tot, function(s, y) {
    t <- s[, 1] + s[, 2]; mean(t < y) + 0.5 * mean(t == y) }))
  for (l in c(0.5, 0.8, 0.95)) {
    a <- (1 - l) / 2
    scored[[paste0("cover_total_", l)]] <- unlist(purrr::map2(ss, tot, function(s, y) {
      q <- stats::quantile(s[, 1] + s[, 2], c(a, 1 - a), names = FALSE); y >= q[1] & y <= q[2] }))
  }
  scored
}

crps_sample <- function(x, y) {
  if (is.na(y)) return(NA_real_)
  n <- length(x); x <- sort(x)
  mean(abs(x - y)) - sum(x * (2 * seq_len(n) - n - 1)) / n^2
}

kde_logscore <- function(x, y, bw = 3) {
  if (is.na(y)) return(NA_real_)
  -log(max(mean(dnorm(y - x, sd = bw)), 1e-8))
}

save_run <- function(scored, run) {
  dist <- score_distribution_checks(scored)
  dist_flat <- dist %>% select(game_id, starts_with("pit")) %>%
    left_join(dist %>% select(game_id, cover) %>% tidyr::unnest(cover) %>%
                tidyr::pivot_wider(names_from = level,
                                   values_from = c(home, away, margin),
                                   names_glue = "cover_{.value}_{level}"),
              by = "game_id")
  out <- summarise_samples(scored) %>% select(-score_samples)
  write_cache(out, backtest_path(run))
  write_cache(dist_flat, backtest_path(run, "_dist"))
  out
}

run_config <- function(run, matches, travel) {
  r <- all_runs()[[run]]
  ov <- if (is.function(r$overrides)) r$overrides() else r$overrides
  if (is.function(r$overrides) && is.null(ov)) {
    message(run, ": component not in p1c_final, skipped"); return(invisible(NULL))
  }
  cfg <- if (is.function(r$config)) r$config() else r$config
  pars <- modifyList(tuned_params(cfg), ov %||% list())
  mod <- shots_ratings_model(pars, name = r$label, travel = travel)
  t0 <- Sys.time()
  s <- walk_forward(mod, matches, seasons = r$seasons, mode = "round", verbose = FALSE)
  message(run, ": ", round(as.numeric(difftime(Sys.time(), t0, units = "mins")), 1), " min")
  save_run(s, run)
}

# Logit temperature fitted on the main run's 2000-2016 walk-forward
# probabilities (by log loss), applied to a fresh harness run.
fit_temperature <- function() {
  b <- read_cache(backtest_path("main")) %>% filter(season %in% TUNE_SEASONS)
  f <- function(t) mean(log_loss(apply_temperature(b$prob_home, t), b$result))
  optimize(f, c(0.5, 2))$minimum
}

run_temperature <- function(matches, travel) {
  tt <- fit_temperature()
  pars <- modifyList(tuned_params("main"), list(temperature = tt))
  mod <- shots_ratings_model(pars, name = sprintf("Shots ratings, temperature %.3f", tt),
                             travel = travel)
  s <- walk_forward(mod, matches, seasons = ALL, mode = "round", verbose = FALSE)
  jsonlite::write_json(list(temperature = tt, fitted_on = range(TUNE_SEASONS)),
                       v2_data_dir("tuning", "shots_temperature.json"), auto_unbox = TRUE)
  save_run(s, "temperature")
}

# ── Residual ML layer ────────────────────────────────────────────────────────

ml_tune <- function(matches, travel, backbone = ML_BACKBONE,
                    out_json = v2_data_dir("tuning", "shots_residual_ml.json")) {
  source(here::here("scripts", "model_v2", "eval", "models", "residual_ml.R"))
  ML_BACKBONE <- backbone
  pars <- modifyList(tuned_params(ML_BACKBONE), list(record = TRUE))
  mod <- shots_ratings_model(pars, travel = travel, samples = FALSE)
  h <- matches %>% filter(!is.na(result), season <= max(TUNE_SEASONS)) %>% arrange(date, game_id)
  mod$predict(h, h %>% slice_tail(n = 1) %>% select(-any_of(RESULT_COLS)), list(season = 2016))
  lg <- sr_log_frame(mod$state()$state)
  out <- list(backbone = ML_BACKBONE)
  for (eng in c("xgboost", "glmnet")) {
    t <- tune_residual_layer(lg, eng, assess_seasons = 2009:2016, train_from = 2000)
    out[[eng]] <- list(best = as.list(t$best %>% select(-.config)),
                       cv_mae = t$results %>% filter(.metric == "mae") %>%
                         semi_join(t$best, by = ".config") %>% pull(mean),
                       backbone_cv_mae = t$backbone$mae)
    message(eng, ": CV MAE ", round(out[[eng]]$cv_mae, 3), " vs backbone ",
            round(t$backbone$mae, 3))
  }
  jsonlite::write_json(out, out_json, auto_unbox = TRUE, pretty = TRUE, digits = 8)
  out
}

run_ml <- function(engine, matches, travel, backbone = ML_BACKBONE,
                   json = v2_data_dir("tuning", "shots_residual_ml.json"),
                   run_name = engine) {
  source(here::here("scripts", "model_v2", "eval", "models", "residual_ml.R"))
  hp <- jsonlite::read_json(json, simplifyVector = TRUE)[[engine]]$best
  runs <- c(RUNS, RUNS_1B)
  lab <- runs[[purrr::detect_index(runs, ~ .x$config == backbone && is.null(.x$overrides))]]$label
  mod <- residual_ml_model(tuned_params(backbone), engine = engine, hyper = hp,
                           travel = travel, name = paste0(lab, " + ", engine, " residual"))
  s <- walk_forward(mod, matches, seasons = ALL, mode = "round", verbose = FALSE)
  save_run(s, run_name)
}

# ── Phase 2 B2: residual layer with lineup features ─────────────────────────
# On the Layer A backbone chosen by rule F (p2_a's parameters). Tuned by
# season CV within 2013-2016; the engine with the lower CV MAE is run.
p2_b2_base <- function() modifyList(tuned_params("p1c_final"),
                                    c(if (!p2_rules()$a_form) list(fast = "none"), WF10))

p2_b2_tune <- function(matches, travel_lu) {
  source(here::here("scripts", "model_v2", "eval", "models", "lineup_ml.R"))
  pars <- modifyList(p2_b2_base(), list(record = TRUE))
  mod <- shots_ratings_model(pars, travel = travel_lu, samples = FALSE)
  h <- matches %>% filter(!is.na(result), season <= max(TUNE_SEASONS_2)) %>% arrange(date, game_id)
  mod$predict(h, h %>% slice_tail(n = 1) %>% select(-any_of(RESULT_COLS)), list(season = 2016))
  d <- b2_training_frame(mod$state()$state, travel_lu, p2_rules()$lu_n)
  out <- list(lu_n = p2_rules()$lu_n, rows = nrow(d))
  for (eng in c("xgboost", "glmnet")) {
    out[[eng]] <- tune_b2(d, eng)
    message(eng, ": CV MAE ", round(out[[eng]]$cv_mae, 3), " vs backbone ", round(out[[eng]]$backbone_cv_mae, 3))
  }
  out$engine <- if (out$xgboost$cv_mae <= out$glmnet$cv_mae) "xgboost" else "glmnet"
  jsonlite::write_json(out, P2_B2_JSON, auto_unbox = TRUE, pretty = TRUE, digits = 8)
  out
}

p2_b2_run <- function(matches, travel_lu) {
  source(here::here("scripts", "model_v2", "eval", "models", "lineup_ml.R"))
  j <- jsonlite::read_json(P2_B2_JSON, simplifyVector = TRUE)
  mod <- b2_model(p2_b2_base(), j$engine, j[[j$engine]]$best, travel_lu, j$lu_n,
                  name = paste0("Layer B2 (", j$engine, " residual, lineup features)"))
  s <- walk_forward(mod, matches, seasons = P2_ALL, mode = "round", verbose = FALSE)
  save_run(s, "p2_b2")
}

# ⚑ Diagnostic, added after the held-out results were seen (the realised
# lineup slope falls after 2018): B1 with beta re-fitted at each season start
# on the trailing four seasons' walk-forward log loss (2012 on), everything
# else as B1. Each season's beta uses completed seasons only. Not a
# candidate; it is reported to show whether the held-out shortfall is beta
# drift.
p2_wfbeta_run <- function(matches, travel_lu, L = 4) {
  b1 <- modifyList(tuned_params(p2_rules()$b1_config), WF10)
  prep <- sr_prepare(matches, travel_lu)
  mods <- new.env(); betas <- list()
  mod <- new_model("Layer B1, walk-forward beta (diagnostic)", function(history, fixtures, context) {
    key <- as.character(context$season)
    if (is.null(mods[[key]])) {
      tr <- max(2012, context$season - L):(context$season - 1)
      fp <- modifyList(b1, list(width_wf = 0))
      bb <- optimize(function(b) sr_fast_loss(prep, modifyList(fp, list(beta_lu = b)), tr), c(-0.1, 0.6), tol = 1e-4)$minimum
      betas[[key]] <<- bb
      rm(list = ls(mods), envir = mods)
      mods[[key]] <- shots_ratings_model(modifyList(b1, list(beta_lu = bb)), travel = travel_lu)
    }
    mods[[key]]$predict(history, fixtures, context)
  })
  s <- walk_forward(mod, matches, seasons = P2_ALL, mode = "round", verbose = FALSE)
  jsonlite::write_json(list(beta_by_season = betas, trailing = L), v2_data_dir("tuning", "shots_p2_wfbeta.json"),
                       auto_unbox = TRUE, pretty = TRUE, digits = 8)
  save_run(s, "p2_wfbeta")
}

# Rule B2 (written before the B2 run): B2 is adopted over its base (p2_a)
# if the round-block bootstrap of its per-game log-loss gain on the harness
# rows of 2014-2016 (2013 has no fit) has a 90% lower bound above 0. If both
# B1 and B2 are adopted, the one with the larger mean gain over p2_a on
# 2014-2016 harness rows ships.
choose_b2 <- function() {
  rows <- function(run) read_cache(backtest_path(run)) %>% filter(season %in% 2014:2016) %>%
    mutate(ll = log_loss(prob_home, result), round_key = paste(season, round_number))
  a <- rows("p2_a"); b2 <- rows("p2_b2"); b1 <- rows("p2_b1")
  g2 <- boot_ll_gain(b2, a); g1 <- boot_ll_gain(b1, a)
  ship <- if (g2$adopt && p2_rules()$adopt_b1) { if (g2$gain > g1$gain) "B2" else "B1" }
          else if (g2$adopt) "B2" else if (p2_rules()$adopt_b1) "B1" else "A"
  list(b2 = g2, b1_harness = g1, ship = ship)
}

# ── Comparison with v1 ───────────────────────────────────────────────────────

# Per-game differences (model - v1) in bits and absolute error, resampled by
# round (season x round blocks) with replacement. Returns the observed total
# bits difference and mean MAE difference with 90% intervals.
bootstrap_vs <- function(a, b, seasons, B = 5000, seed = 2027) {
  d <- inner_join(a %>% select(game_id, season, round_number, bits, abs_err),
                  b %>% select(game_id, bits_b = bits, abs_err_b = abs_err),
                  by = "game_id") %>%
    filter(season %in% seasons) %>%
    mutate(block = paste(season, round_number), dbits = bits - bits_b,
           dabs = abs_err - abs_err_b)
  blk <- d %>% group_by(block) %>%
    summarise(dbits = sum(dbits), dabs = sum(dabs), n = n(), .groups = "drop")
  set.seed(seed)
  boots <- replicate(B, {
    i <- sample.int(nrow(blk), replace = TRUE)
    c(sum(blk$dbits[i]) * nrow(d) / sum(blk$n[i]), sum(blk$dabs[i]) / sum(blk$n[i]))
  })
  tibble(view = paste0(min(seasons), "-", max(seasons)), games = nrow(d),
         d_bits = sum(d$dbits), bits_lo = quantile(boots[1, ], 0.05),
         bits_hi = quantile(boots[1, ], 0.95), p_bits_better = mean(boots[1, ] > 0),
         d_mae = mean(d$dabs), mae_lo = quantile(boots[2, ], 0.05),
         mae_hi = quantile(boots[2, ], 0.95), p_mae_better = mean(boots[2, ] < 0))
}

fmt_table <- function(df, digits = 3) {
  df <- df %>% mutate(across(where(is.numeric), ~ round(.x, digits)))
  hdr <- paste0("| ", paste(names(df), collapse = " | "), " |")
  sep <- paste0("|", paste(rep("---", ncol(df)), collapse = "|"), "|")
  rows <- apply(df, 1, function(r) paste0("| ", paste(trimws(r), collapse = " | "), " |"))
  paste(c(hdr, sep, rows), collapse = "\n")
}

views_table <- function(all) {
  v <- list(`2012-2026` = ALL, `2017-2026 (held out)` = HELD_OUT, `2021-2026 (recent)` = RECENT,
            `2000-2016 (tuning)` = TUNE_SEASONS)
  purrr::imap_dfr(v, function(s, nm) {
    all %>% filter(season %in% s) %>% group_by(model) %>%
      filter(all(s %in% season)) %>%
      group_modify(~ summarise_scores(.x)) %>% ungroup() %>% mutate(view = nm)
  }) %>% select(view, model, games, bits, mae, tips, log_loss, brier, rmse_margin,
                any_of("score_rmse"))
}

load_runs <- function() {
  runs <- c(names(RUNS), "temperature", "xgboost", "glmnet")
  have <- runs[file.exists(vapply(runs, backtest_path, ""))]
  setNames(lapply(have, function(r) read_cache(backtest_path(r))), have)
}

write_results <- function(path = here::here("docs", "model-v2", "phase1-shots-results.md")) {
  runs <- load_runs()
  v1 <- read_cache(v2_data_dir("backtests", "v1_2012_2026_round.parquet")) %>%
    filter(model == "v1 Elo (preseason fix)")
  all <- bind_rows(c(runs, list(v1 = v1)))
  main <- runs$main
  final <- runs$combined %||% main   # the recommended backbone

  views <- views_table(all)

  boot <- bind_rows(lapply(names(runs), function(r) {
    bind_rows(bootstrap_vs(runs[[r]], v1, HELD_OUT), bootstrap_vs(runs[[r]], v1, RECENT),
              bootstrap_vs(runs[[r]], v1, ALL)) %>% mutate(model = runs[[r]]$model[1], .before = 1)
  }))
  boot_main_vs <- bind_rows(lapply(setdiff(names(runs), "main"), function(r) {
    bind_rows(bootstrap_vs(runs[[r]], main, HELD_OUT), bootstrap_vs(runs[[r]], main, RECENT)) %>%
      mutate(model = paste(runs[[r]]$model[1], "- main"), .before = 1)
  }))

  boot_ml <- bind_rows(lapply(intersect(c("xgboost", "glmnet"), names(runs)), function(r) {
    bind_rows(bootstrap_vs(runs[[r]], final, HELD_OUT), bootstrap_vs(runs[[r]], final, RECENT)) %>%
      mutate(model = paste(r, "residual layer - its backbone"), .before = 1)
  }))

  by_season <- all %>% filter(season %in% ALL, model %in% c(main$model[1], final$model[1], v1$model[1])) %>%
    group_by(season, model) %>% group_modify(~ summarise_scores(.x)) %>% ungroup() %>%
    select(season, model, bits, mae) %>%
    tidyr::pivot_wider(names_from = model, values_from = c(bits, mae))
  tips <- load_squiggle()$tips
  ref <- squiggle_reference(tips, seasons = HELD_OUT)
  by_season <- by_season %>%
    left_join(ref %>% filter(source == "Aggregate") %>% select(season, aggregate_bits = bits, aggregate_mae = mae), by = "season") %>%
    left_join(ref %>% filter(source == "Punters") %>% select(season, punters_bits = bits, punters_mae = mae), by = "season") %>%
    left_join(ref %>% filter(rank_bits == 1) %>% group_by(season) %>%
                summarise(best_bits = max(bits), best_source = first(source), .groups = "drop"), by = "season") %>%
    left_join(ref %>% group_by(season) %>% summarise(best_mae = min(mae, na.rm = TRUE), .groups = "drop"), by = "season")
  # Where the main model would have ranked on Squiggle (bits), held-out seasons
  rank_tbl <- final %>% filter(season %in% HELD_OUT) %>% group_by(season) %>%
    summarise(bits = sum(bits), mae = mean(abs_err), .groups = "drop") %>%
    left_join(tips %>% filter(year %in% HELD_OUT, !is.na(correct)) %>%
                group_by(season = year, source) %>% summarise(b = sum(bits), e = mean(err), .groups = "drop") %>%
                group_by(season) %>% summarise(sources = n(), bits_vec = list(b), mae_vec = list(e), .groups = "drop"),
              by = "season") %>%
    mutate(rank_bits = purrr::map2_int(bits, bits_vec, ~ 1L + sum(.y > .x)),
           rank_mae = purrr::map2_int(mae, mae_vec, ~ 1L + sum(.y < .x, na.rm = TRUE))) %>%
    select(season, bits, mae, rank_bits, rank_mae, sources)

  ref_tot <- ref %>% filter(source %in% c("Aggregate", "Punters", "PlusSixOne")) %>%
    group_by(source) %>% filter(n() == length(HELD_OUT)) %>%
    summarise(mae_seasons = sum(!is.na(mae)), mae = weighted.mean(mae, games, na.rm = TRUE),
              games = sum(games), bits = sum(bits), .groups = "drop")

  calib <- function(d, s) d %>% filter(season %in% s) %>% group_by(model) %>%
    group_modify(~ calibration_table(.x)) %>% ungroup()
  cal <- calib(bind_rows(main, final, runs$temperature, v1), HELD_OUT)

  covg <- purrr::imap_dfr(runs, function(d, r) {
    dd <- read_cache(backtest_path(r, "_dist")) %>%
      inner_join(d %>% select(game_id, season, model), by = "game_id")
    purrr::imap_dfr(list(`2017-2026` = HELD_OUT, `2012-2026` = ALL), function(s, nm) {
      x <- dd %>% filter(season %in% s)
      tibble(model = d$model[1], view = nm, level = c(0.5, 0.8, 0.95),
             home = c(mean(x$cover_home_0.5), mean(x$cover_home_0.8), mean(x$cover_home_0.95)),
             away = c(mean(x$cover_away_0.5), mean(x$cover_away_0.8), mean(x$cover_away_0.95)),
             margin = c(mean(x$cover_margin_0.5), mean(x$cover_margin_0.8), mean(x$cover_margin_0.95)))
    })
  })
  final_run <- names(runs)[vapply(runs, function(d) identical(d$model[1], final$model[1]), TRUE)][1]
  pit <- read_cache(backtest_path(final_run, "_dist")) %>%
    inner_join(final %>% select(game_id, season), by = "game_id") %>%
    filter(season %in% ALL) %>%
    tidyr::pivot_longer(starts_with("pit_"), names_to = "what", values_to = "pit") %>%
    mutate(decile = cut(pit, seq(0, 1, 0.1), include.lowest = TRUE)) %>%
    count(what, decile) %>% group_by(what) %>% mutate(share = n / sum(n)) %>% ungroup() %>%
    select(-n) %>% tidyr::pivot_wider(names_from = what, values_from = share)

  sim_vs_actual <- function(d) d %>% filter(season %in% ALL) %>%
    mutate(period = if_else(season %in% HELD_OUT, "2017-2026", "2012-2016")) %>%
    group_by(model, period) %>%
    summarise(games = n(),
              sim_total_sd = sqrt(mean(sim_total_sd^2)),
              actual_total_sd = sd(home_points + away_points - sim_total),
              sim_margin_sd = sqrt(mean(sim_margin_sd^2)),
              actual_margin_sd = sqrt(mean((margin - mean_margin)^2)),
              sim_home_sd = sqrt(mean(sim_home_sd^2)),
              actual_home_sd = sqrt(mean((home_points - pred_home_score)^2)),
              sim_score_cor = mean(sim_cor),
              actual_score_cor = cor(home_points - pred_home_score, away_points - pred_away_score),
              sim_draw_rate = mean(sim_draw), actual_draw_rate = mean(result == 0.5),
              .groups = "drop")
  sva <- bind_rows(lapply(runs[intersect(names(runs), c("main", "combined", "points", "no_conv"))], sim_vs_actual))

  cfgs <- unique(purrr::map_chr(RUNS, "config"))
  cfgs <- cfgs[file.exists(v2_data_dir("tuning", paste0("shots_", cfgs, ".json")))]
  tuned <- purrr::map_dfr(cfgs, function(cfg) {
    p <- jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", cfg, ".json")), simplifyVector = TRUE)
    tibble(config = cfg, param = names(p$tuned), value = unlist(p$tuned),
           loss_2000_2016 = p$log_loss)
  }) %>% tidyr::pivot_wider(names_from = config, values_from = value, id_cols = param)
  losses <- purrr::map_dfr(cfgs, function(cfg) {
    p <- jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", cfg, ".json")), simplifyVector = TRUE)
    tibble(config = cfg, start_loss = p$start_loss, tuned_loss = p$log_loss, evals = p$evals,
           minutes = p$minutes)
  })

  lines <- c(
    "# Phase 1 shots-ratings model: generated results",
    "",
    sprintf("Generated by `scripts/model_v2/eval/run_shots_backtest.R` on %s. Walk-forward by round.", Sys.Date()),
    "Narrative and recommendation: `phase1-shots-model.md`. v1 = v1 Elo (preseason fix).",
    "",
    "## Scorecard by view", "", fmt_table(views, 3), "",
    "## Bootstrap vs v1 (per-game differences, resampled by round, 90% intervals)", "",
    "`d_bits` = total bits difference over the view (model - v1); `d_mae` = MAE difference (negative is better).", "",
    fmt_table(boot, 3), "",
    "## Ablations vs the main model (bootstrap, 90% intervals)", "",
    fmt_table(boot_main_vs, 3), "",
    "## Residual ML layer vs its backbone (bootstrap, 90% intervals)", "",
    fmt_table(boot_ml, 3), "",
    "## By season: main and combined vs v1, with Squiggle reference lines", "",
    fmt_table(by_season, 2), "",
    "## Squiggle reference totals, 2017-2026", "", fmt_table(ref_tot, 2), "",
    paste0("## Where ", final$model[1], " would have ranked on Squiggle (held-out seasons)"), "",
    "Rank among every Squiggle source that season (Squiggle's own game counts; ours are all games).", "",
    fmt_table(rank_tbl, 2), "",
    "## Calibration, 2017-2026 (favourite's probability vs how often it won)", "",
    fmt_table(cal, 3), "",
    "## Interval coverage of simulated scores", "", fmt_table(covg, 3), "",
    paste0("## PIT deciles, ", final$model[1], ", 2012-2026 (each should be 0.10)"), "", fmt_table(pit, 3), "",
    "## Simulated vs actual spread", "",
    "`actual_*_sd` is the RMS of (actual - predicted mean); `sim_*_sd` is the RMS of the per-game simulated SDs.", "",
    fmt_table(sva, 3), "",
    "## Tuned parameters (2000-2016 walk-forward log loss)", "", fmt_table(tuned, 4), "",
    fmt_table(losses, 5)
  )
  ml <- v2_data_dir("tuning", "shots_residual_ml.json")
  if (file.exists(ml)) {
    j <- jsonlite::read_json(ml, simplifyVector = TRUE)
    lines <- c(lines, "", "## Residual ML layer: tuned hyper-parameters (season CV within 2000-2016)", "",
               paste0("Backbone: `", j$backbone, "`."), "",
               fmt_table(purrr::imap_dfr(j[setdiff(names(j), "backbone")], ~ tibble(engine = .y,
                 hyper = paste(names(.x$best), signif(unlist(.x$best), 4), sep = "=", collapse = ", "),
                 cv_mae = .x$cv_mae, backbone_cv_mae = .x$backbone_cv_mae)), 3))
  }
  writeLines(lines, path)
  invisible(list(views = views, boot = boot, boot_main_vs = boot_main_vs))
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  if (!length(args)) args <- c(names(RUNS), "temperature", "ml_tune", "xgboost", "glmnet", "report")
  matches <- read_cache(v2_data_dir("matches.parquet"))
  travel <- load_travel()
  if (any(grepl("^p2_|report_2", args))) {
    source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))
    travel_lu <- add_lineups(travel)
  }
  for (a in args) {
    if (a %in% names(RUNS_2)) run_config(a, matches, travel_lu)
    else if (a %in% names(all_runs())) run_config(a, matches, travel)
    else if (a == "p2_rules") {
      prep <- sr_prepare(matches, travel_lu)
      fo <- choose_form_2(prep); b1 <- choose_b1(prep, fo)
      out <- list(a_form = fo$a_form, b1_form = fo$b1_form, b1_config = fo$b1_config,
                  boot_form_b1 = fo$boot_b1, boot_form_a = fo$boot_a,
                  adopt_b1 = b1$adopt, boot_b1_vs_a = b1$boot, ll_2013_2016 = as.list(b1$ll),
                  level2 = b1$level2, level3 = b1$level3, lu_n = choose_lu_n(),
                  rule = "adopt if the 10% quantile of the round-block bootstrap mean per-game log-loss gain (2013-2016, B = 5000) > 0")
      jsonlite::write_json(out, P2_RULES_JSON, auto_unbox = TRUE, pretty = TRUE, digits = 8)
      str(out)
    }
    else if (a == "p2_b2_tune") p2_b2_tune(matches, travel_lu)
    else if (a == "p2_b2") p2_b2_run(matches, travel_lu)
    else if (a == "p2_wfbeta") p2_wfbeta_run(matches, travel_lu)
    else if (a == "report_2") { source(here::here("scripts", "model_v2", "eval", "report_phase2.R")); r <- write_results_2(); print(r$views, n = 200, width = 200) }
    else if (a == "width_choice") {
      w <- choose_width(sr_prepare(matches, travel))
      jsonlite::write_json(w, WIDTH_JSON, auto_unbox = TRUE, pretty = TRUE, digits = 8)
      print(w)
    }
    else if (a == "report_1c") { r <- write_results_1c(); print(r$views, n = 200, width = 200) }
    else if (a == "ml_tune_1b") ml_tune(matches, travel, "p1b_final", ML_1B_JSON)
    else if (a %in% c("xgboost_1b", "glmnet_1b"))
      run_ml(sub("_1b$", "", a), matches, travel, "p1b_final", ML_1B_JSON, paste0("1b_", sub("_1b$", "", a)))
    else if (a == "ml_tune_1bc") ml_tune(matches, travel, "p1b_coherent", ML_1BC_JSON)
    else if (a %in% c("xgboost_1bc", "glmnet_1bc"))
      run_ml(sub("_1bc$", "", a), matches, travel, "p1b_coherent", ML_1BC_JSON, paste0("1bc_", sub("_1bc$", "", a)))
    else if (a == "report_1b") { r <- write_results_1b(); print(r$views, n = 200, width = 200) }
    else if (a == "temperature") run_temperature(matches, travel)
    else if (a == "ml_tune") ml_tune(matches, travel)
    else if (a %in% c("xgboost", "glmnet")) run_ml(a, matches, travel)
    else if (a == "report") { r <- write_results(); print(r$views, n = 100, width = 200) }
    else stop("unknown run ", a)
  }
}
